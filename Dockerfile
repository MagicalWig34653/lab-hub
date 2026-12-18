# Mehrstufiges Image: baut die PWA (WP-H9) und das Backend; das Backend liefert die PWA statisch aus (PWA_DIR).
# Read-only Root: Die PWA liegt fest im Image unter /usr/share/lab-hub/pwa, zur Laufzeit wird nichts geschrieben.
# Entrypoint liest <NAME>_FILE-Secrets.
FROM node:24-bookworm-slim AS pwa
ARG BUILD_REVISION=unknown
ENV BUILD_REVISION=${BUILD_REVISION}
WORKDIR /src/pwa
COPY pwa/package.json pwa/package-lock.json ./
RUN npm ci
COPY pwa/ ./
RUN npm run build

FROM swift:6.2-jammy AS build
WORKDIR /src
COPY backend/ ./
RUN swift build -c release --product App --static-swift-stdlib --force-resolved-versions --explicit-target-dependency-import-check=error
FROM ubuntu:22.04
# openssh-client: `backup-upload` copies backups by SFTP. Its askpass script is in the image because /tmp is mounted noexec.
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl libcurl4 openssh-client tzdata && rm -rf /var/lib/apt/lists/* \
 && printf '#!/bin/sh\nprintf "%%s\\n" "$LH_SSH_SECRET"\n' > /usr/local/bin/labhub-askpass && chmod 0755 /usr/local/bin/labhub-askpass \
 && useradd --system --uid 10001 --create-home labhub \
 && install -d -o labhub -g labhub -m 0750 /var/lib/lab-hub/objects
COPY --from=build /src/.build/release/App /usr/local/bin/lab-hub
# F-03: Lizenz-/Copyright-Texte der statisch eingebundenen Drittanbieter (BoringSSL), siehe legal/THIRD-PARTY-NOTICES.md
COPY legal/ /usr/share/doc/lab-hub/legal/
COPY --from=pwa /src/pwa/build /usr/share/lab-hub/pwa
COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
ENV PWA_DIR=/usr/share/lab-hub/pwa
USER labhub
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
CMD ["serve", "--env", "production", "--hostname", "0.0.0.0", "--port", "8080"]
