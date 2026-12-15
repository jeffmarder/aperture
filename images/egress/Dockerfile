# The Aperture egress proxy: CONNECT-only, allowlisted, no TLS interception (see proxy.py).
# Stdlib only: no packages to install. Copied from Daedalus; see docs/lineage.md.
# Build from the repository root with bin/build-images.
FROM docker.io/library/python:3.13-slim-trixie@sha256:aaf08c5490d52cd92bc27142a5215b1e47355a5eaf9adfad2a0fbc022d0b5490
COPY match.py proxy.py /app/
WORKDIR /app
USER nobody
ENTRYPOINT ["python3", "-u", "/app/proxy.py"]
