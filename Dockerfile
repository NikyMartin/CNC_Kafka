FROM apache/kafka:4.4.0

USER root
RUN mkdir -p /var/lib/kafka/data \
    && chown -R 1000:1000 /var/lib/kafka/data

USER appuser
