FROM debian:bookworm-slim

ARG AGW_VERSION=v1.8.1

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    && rm -rf /var/lib/apt/lists/*

# Pinned release binary (checksum verified by official installer).
RUN curl -sL https://agentgateway.dev/install | bash -s -- --version "${AGW_VERSION}"
ENV PATH="/usr/local/bin:/root/.agentgateway/bin:${PATH}"

WORKDIR /app
COPY config.yaml /app/config.yaml

ENV RUST_LOG=agentgateway=info
EXPOSE 8080

CMD ["agentgateway", "-f", "/app/config.yaml"]