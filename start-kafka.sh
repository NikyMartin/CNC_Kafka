#!/usr/bin/env bash
set -euo pipefail

work_dir="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
cd "$work_dir"
umask 077

if ! command -v docker >/dev/null 2>&1; then
  printf 'Docker CLI is not installed or is not in PATH.\n' >&2
  exit 1
fi
if ! docker info >/dev/null 2>&1; then
  printf 'Docker daemon is unavailable. Start Docker and try again.\n' >&2
  exit 1
fi
if ! docker image inspect kafka-dev:4.4.0 >/dev/null 2>&1; then
  printf 'Required image kafka-dev:4.4.0 is missing.\n' >&2
  printf 'Build it first with: %s/build-kafka-image.sh\n' "$work_dir" >&2
  exit 1
fi

for file in server.truststore.jks kafka_server.csr kafka_server.key intermediate.pem intermediate.key; do
  if [[ ! -f $file ]]; then
    printf 'Required file is missing: %s\n' "$work_dir/$file" >&2
    exit 1
  fi
done

if ! command -v ip >/dev/null 2>&1; then
  printf 'The ip command is required to detect this host’s advertised IPv4 address.\n' >&2
  exit 1
fi

default_iface="$(ip -4 route show default | awk 'NR == 1 { for (i = 1; i <= NF; i++) if ($i == "dev") { print $(i + 1); exit } }')"
if [[ -z $default_iface ]]; then
  printf 'Could not determine the host interface from the default route.\n' >&2
  exit 1
fi

advertised_ip="$(ip -4 -o addr show dev "$default_iface" scope global | awk 'NR == 1 { split($4, a, "/"); print a[1] }')"
if [[ -z $advertised_ip ]]; then
  printf 'Could not determine an IPv4 address on interface %s.\n' "$default_iface" >&2
  exit 1
fi

certificate_changed=0
existing_store_matches_ip=0
if [[ -f broker.keystore.jks ]] && \
  keytool -list -v -keystore broker.keystore.jks -storepass changeit 2>/dev/null | \
    grep -Fq "IPAddress: $advertised_ip" && \
  keytool -list -v -keystore broker.keystore.jks -storepass changeit 2>/dev/null | \
    grep -Eq 'Certificate chain length: [2-9]'; then
  existing_store_matches_ip=1
fi

if (( existing_store_matches_ip == 0 )); then
  stage_dir="$(mktemp -d "$work_dir/.broker-cert.XXXXXX")"
  trap 'rm -rf "$stage_dir"' EXIT HUP INT TERM
  if [[ -f intermediate.srl ]]; then
    cp intermediate.srl "$stage_dir/intermediate.srl"
  fi

  openssl x509 -req -sha256 \
    -extfile <(printf 'subjectAltName=IP:%s\n' "$advertised_ip") \
    -in kafka_server.csr \
    -CA intermediate.pem \
    -CAkey intermediate.key \
    -CAcreateserial \
    -CAserial "$stage_dir/intermediate.srl" \
    -out "$stage_dir/kafka_server.pem" \
    -days 365

  openssl pkcs12 -export \
    -in "$stage_dir/kafka_server.pem" \
    -inkey kafka_server.key \
    -certfile intermediate.pem \
    -out "$stage_dir/kafka_server.pfx" \
    -passout pass:changeit

  keytool -importkeystore \
    -srckeystore "$stage_dir/kafka_server.pfx" \
    -destkeystore "$stage_dir/broker.keystore.jks" \
    -srcstoretype PKCS12 \
    -deststoretype PKCS12 \
    -srcstorepass changeit \
    -deststorepass changeit \
    -noprompt

  if ! keytool -list -v -keystore "$stage_dir/broker.keystore.jks" \
    -storepass changeit 2>/dev/null | grep -Fq "IPAddress: $advertised_ip"; then
    printf 'Generated keystore does not contain the detected host IP %s.\n' "$advertised_ip" >&2
    exit 1
  fi

  mv "$stage_dir/kafka_server.pem" kafka_server.pem
  mv "$stage_dir/kafka_server.pfx" kafka_server.pfx
  mv "$stage_dir/broker.keystore.jks" broker.keystore.jks
  if [[ -f "$stage_dir/intermediate.srl" ]]; then
    mv "$stage_dir/intermediate.srl" intermediate.srl
  fi
  chmod 600 kafka_server.pem kafka_server.pfx broker.keystore.jks
  certificate_changed=1
  printf 'Generated broker certificate and keystore for %s.\n' "$advertised_ip"
else
  printf 'Reusing broker keystore for %s.\n' "$advertised_ip"
fi

if [[ ! -f .env ]] || ! grep -q '^KAFKA_CLUSTER_ID=.' .env; then
  cluster_id="$(docker run --rm --entrypoint /opt/kafka/bin/kafka-storage.sh kafka-dev:4.4.0 random-uuid)"
  printf 'KAFKA_CLUSTER_ID=%s\n' "$cluster_id" > .env
fi

properties_tmp="$(mktemp "$work_dir/.server.properties.XXXXXX")"
trap 'rm -f "$properties_tmp"; if [[ -n ${stage_dir:-} ]]; then rm -rf "$stage_dir"; fi' EXIT HUP INT TERM
cat > "$properties_tmp" <<EOF
process.roles=broker,controller
node.id=1
controller.quorum.bootstrap.servers=localhost:29094
controller.listener.names=CONTROLLER
listeners=PLAINTEXT://0.0.0.0:9092,SSL://0.0.0.0:9093,CONTROLLER://0.0.0.0:29094
advertised.listeners=PLAINTEXT://${advertised_ip}:9092,SSL://${advertised_ip}:9093
listener.security.protocol.map=CONTROLLER:PLAINTEXT,PLAINTEXT:PLAINTEXT,SSL:SSL
security.inter.broker.protocol=PLAINTEXT
log.dirs=/var/lib/kafka/data

ssl.keystore.location=/etc/kafka/secrets/broker.keystore.jks
ssl.keystore.type=PKCS12
ssl.keystore.password=changeit
ssl.key.password=changeit
ssl.truststore.location=/etc/kafka/secrets/server.truststore.jks
ssl.truststore.type=JKS
ssl.truststore.password=changeit
ssl.client.auth = required

offsets.topic.replication.factor=1
transaction.state.log.replication.factor=1
transaction.state.log.min.isr=1
group.initial.rebalance.delay.ms=0
num.partitions=3
EOF

properties_changed=0
if [[ ! -f server.properties ]] || ! cmp -s "$properties_tmp" server.properties; then
  mv "$properties_tmp" server.properties
  properties_changed=1
else
  rm -f "$properties_tmp"
fi

chown 1000:1000 server.properties broker.keystore.jks server.truststore.jks
chmod 600 server.properties broker.keystore.jks server.truststore.jks

if (( certificate_changed == 1 || properties_changed == 1 )); then
  docker-compose -p secure-kafka -f compose.yaml up -d --force-recreate
else
  docker-compose -p secure-kafka -f compose.yaml up -d
fi
printf 'Started Kafka with PLAINTEXT at %s:9092 and mTLS at %s:9093.\n' "$advertised_ip" "$advertised_ip"
