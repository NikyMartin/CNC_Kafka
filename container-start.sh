#!/usr/bin/env bash
set -euo pipefail

/opt/kafka/bin/kafka-storage.sh format \
  --ignore-formatted \
  --standalone \
  --cluster-id "$KAFKA_CLUSTER_ID" \
  --config /etc/kafka/server.properties

exec /opt/kafka/bin/kafka-server-start.sh /etc/kafka/server.properties
