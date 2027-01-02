# Mehrstufiges Image: baut die PWA (WP-H9) und das Backend; das Backend liefert die PWA statisch aus (PWA_DIR).
# Read-only Root: Die PWA liegt fest im Image unter /usr/share/lab-hub/pwa, zur Laufzeit wird nichts geschrieben.
# Entrypoint liest <NAME>_FILE-Secrets.
FROM node:24-bookworm-slim AS pwa-packages
WORKDIR /src/pwa
COPY pwa/package.json pwa/package-lock.json ./
RUN npm ci

FROM pwa-packages AS pwa
ARG BUILD_REVISION=unknown
ENV BUILD_REVISION=${BUILD_REVISION}
COPY pwa/ ./
RUN npm run build

# Only the built files. Every build of the PWA gives other file names (the build date is part of the scripts). For images of
# several architectures build this stage once and pass the result to each of them: --build-context pwa-files=<dir>
# (.github/workflows/docker.yml); replicas on different architectures then answer with the same files.
FROM scratch AS pwa-files
COPY --from=pwa /src/pwa/build /

FROM swift:6.2-jammy AS build
WORKDIR /src
COPY backend/ ./
RUN swift build -c release --product App --static-swift-stdlib --force-resolved-versions --explicit-target-dependency-import-check=error
# Fails the build when a shipped Swift or npm package has no licence text
FROM pwa-packages AS licenses
COPY --from=build /src/Package.resolved /tmp/Package.resolved
COPY --from=build /src/.build/checkouts /tmp/checkouts
COPY scripts/collect-licenses.mjs /tmp/collect-licenses.mjs
COPY legal/npm-texts /tmp/npm-texts
RUN node /tmp/collect-licenses.mjs --resolved /tmp/Package.resolved --checkouts /tmp/checkouts --npm /src/pwa --texts /tmp/npm-texts --out /tmp/THIRD-PARTY-LICENSES.txt

FROM ubuntu:22.04
# qpdf: unlocks password protected PDFs for the inbox (card E6DED770), password via stdin only.
# openssh-client: `backup-upload` copies backups by SFTP. Its askpass script is in the image because /tmp is mounted noexec.
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl libcurl4 openssh-client qpdf tzdata && rm -rf /var/lib/apt/lists/* \
 && printf '#!/bin/sh\nprintf "%%s\\n" "$LH_SSH_SECRET"\n' > /usr/local/bin/labhub-askpass && chmod 0755 /usr/local/bin/labhub-askpass \
 && useradd --system --uid 10001 --create-home labhub \
 && install -d -o labhub -g labhub -m 0750 /var/lib/lab-hub/objects
COPY --from=build /src/.build/release/App /usr/local/bin/lab-hub
# F-03: Lizenz-/Copyright-Texte der statisch eingebundenen Drittanbieter (BoringSSL), siehe legal/THIRD-PARTY-NOTICES.md
COPY legal/ /usr/share/doc/lab-hub/legal/
COPY --from=pwa-files / /usr/share/lab-hub/pwa
COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
# Licence and notice texts of the packages in the binary and the PWA, Swift runtime and ICU (statically linked), source notice
COPY --from=licenses /tmp/THIRD-PARTY-LICENSES.txt /usr/share/doc/lab-hub/legal/THIRD-PARTY-LICENSES.txt
COPY --from=build /usr/share/swift/LICENSE.txt /usr/share/doc/lab-hub/legal/third-party/swift/LICENSE.txt
COPY LICENSE /usr/share/doc/lab-hub/LICENSE
COPY scripts/image-package-list.sh /tmp/image-package-list.sh
RUN sh /tmp/image-package-list.sh /usr/local/bin/lab-hub && rm /tmp/image-package-list.sh
ENV PWA_DIR=/usr/share/lab-hub/pwa
USER labhub
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
CMD ["serve", "--env", "production", "--hostname", "0.0.0.0", "--port", "8080"]
