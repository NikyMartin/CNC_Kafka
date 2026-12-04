#!/bin/bash
set -euo pipefail

usage() {
  printf 'Usage: %s <broker-ipv4> <topic>\n' "$0" >&2
  printf 'Example: %s 10.58.239.251 notifications\n' "$0" >&2
}

if [[ $# -ne 2 ]]; then
  usage
  exit 2
fi

broker_ip=$1
topic=$2

if [[ ! $broker_ip =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
  printf 'Invalid IPv4 address: %s\n' "$broker_ip" >&2
  usage
  exit 2
fi

IFS=. read -r -a octets <<< "$broker_ip"
for octet in "${octets[@]}"; do
  if (( 10#$octet > 255 )); then
    printf 'Invalid IPv4 address: %s\n' "$broker_ip" >&2
    usage
    exit 2
  fi
done

if [[ -z $topic ]]; then
  printf 'Topic name must not be empty.\n' >&2
  usage
  exit 2
fi

client_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

exec docker run --rm -it --user 0:0 \
  --workdir /opt/kafka/bin \
  -v "$client_dir:/opt/kafka/bin/client:ro" \
  --entrypoint /opt/kafka/bin/kafka-console-consumer.sh \
  kafka-dev:4.4.0 \
  --bootstrap-server "${broker_ip}:9093" \
  --topic "$topic" \
  --command-config client/client-ssl.properties
