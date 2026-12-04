# WP-BR2: Image der Scan-Bridge (docs/SCAN-BRIDGE.md). Kontext ist der Ordner bridge/.
#   Bridge:        docker build -t lab-hub-bridge bridge                      (linux/amd64 und linux/arm64, kein Push ohne Zielvorgabe des Nutzers)
#   Tests:         docker build --target test -t lab-hub-bridge-test bridge && docker run --rm lab-hub-bridge-test
#   eSCL-Attrappe: docker build --target escl-fake -t lab-hub-bridge-escl bridge   (nur für Tests, scripts/e2e-scan-bridge-sane.sh)
#
# Ubuntu 24.04: sane-utils/libsane1 1.2.1 (scanimage, Backend `test`), sane-airscan 0.99.x (eSCL, WSD). Die Bridge startet nur `scanimage`
# als eigenen Prozess (GPL-Programme, Lizenzen in docs/LIZENZEN.md); sie linkt nicht gegen libsane. Betrieb: read-only Root, tmpfs für /tmp,
# Volume für die Zwischenablage (BRIDGE_SPOOL_DIR), kein offener Port, ohne Root.
ARG SANE_PACKAGES="sane-utils libsane1 sane-airscan ca-certificates libcurl4t64"

FROM swift:6.2-noble AS build
WORKDIR /src
COPY Package.swift ./
COPY Sources/ Sources/
# Tests/ nur, damit SwiftPM das Testziel auflösen kann; gebaut wird allein das Produkt
COPY Tests/ Tests/
RUN swift build -c release --product lab-hub-bridge --static-swift-stdlib

FROM ubuntu:24.04 AS bridge
ARG SANE_PACKAGES
RUN apt-get update && apt-get install -y --no-install-recommends ${SANE_PACKAGES} && rm -rf /var/lib/apt/lists/* \
 # nur sane-airscan (Eintrag in dll.d): keine USB-Suche aller Backends, kein doppeltes eSCL-Gerät über das Backend `escl`
 && printf '# WP-BR2: nur sane-airscan (siehe dll.d/airscan); weitere Backends per SANE_CONFIG_DIR\n' > /etc/sane.d/dll.conf \
 && useradd --system --uid 10001 --create-home labhub \
 && install -d -o labhub -g labhub -m 0750 /var/lib/lab-hub-bridge/spool
COPY --from=build /src/.build/release/lab-hub-bridge /usr/local/bin/lab-hub-bridge
USER labhub
ENV HOME=/tmp TMPDIR=/tmp BRIDGE_SPOOL_DIR=/var/lib/lab-hub-bridge/spool
VOLUME ["/var/lib/lab-hub-bridge/spool"]
ENTRYPOINT ["/usr/local/bin/lab-hub-bridge"]

# Tests mit echten Werkzeugen: SANE `test`-Backend, sane-airscan gegen die eSCL-Attrappe, qpdf prüft die erzeugten PDFs
FROM swift:6.2-noble AS test
ARG SANE_PACKAGES
RUN apt-get update && apt-get install -y --no-install-recommends ${SANE_PACKAGES} qpdf python3 && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY . .
CMD ["swift", "test"]

# eSCL-Attrappe für das E2E (nur Python-Standardbibliothek)
FROM ubuntu:24.04 AS escl-fake
RUN apt-get update && apt-get install -y --no-install-recommends python3 && rm -rf /var/lib/apt/lists/* && useradd --system --uid 10001 fake
COPY test-support/escl_fake.py /usr/local/bin/escl_fake.py
USER fake
ENTRYPOINT ["python3", "-I", "/usr/local/bin/escl_fake.py", "--host", "0.0.0.0"]

# Standardziel ist die Bridge
FROM bridge
