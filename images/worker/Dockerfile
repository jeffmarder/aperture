# syntax=docker/dockerfile:1.7
# The Aperture contained agent: Anthropic's unmodified Claude Code, headless, in a container with no
# browser. Copied from Daedalus's builder worker (see docs/lineage.md). The brain drives `claude` over
# this container's stdio and passes Claude Code's own controls as the command's arguments; this image
# adds only the PreToolUse hook (baked, read-only) and the entrypoint that reads the secrets file once
# and deletes it. Build from the repository root with bin/build-images.

# trixie, not bookworm: bookworm's expat is permanently vulnerable to CVE-2025-59375; trixie-security
# ships the fix. Pinned by digest.
FROM docker.io/library/node:22-trixie-slim@sha256:b0ea3309e53992217c31c10aea3ef3ce47c3fffba7416a1e4a5a60b60373b1ed

# Pin Claude Code to the version the checks ran against (spikes/stack3/README.md). Bump deliberately
# and re-run them.
ARG CLAUDE_CODE_VERSION=2.1.347

# tini: correct PID 1 and signal forwarding (an interrupt or a stop reaches Claude Code cleanly).
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates tini \
    && rm -rf /var/lib/apt/lists/*

# pnpm 10, not 11: pnpm 11 stopped honoring `only-built-dependencies[]=` for global installs, which
# silently skips Claude Code's native-binary postinstall ("native binary not installed").
ENV PNPM_HOME="/pnpm"
ENV PATH="$PNPM_HOME:$PATH"
ARG PNPM_VERSION=10.34.5
RUN corepack enable && corepack prepare pnpm@${PNPM_VERSION} --activate
RUN echo "only-built-dependencies[]=@anthropic-ai/claude-code" > /root/.npmrc
RUN pnpm install -g "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" && chmod -R a+rX /pnpm

COPY images/worker/deny-other-tools.mjs /opt/aperture/deny-other-tools.mjs
COPY images/worker/entrypoint.mjs /opt/aperture/entrypoint.mjs
RUN chmod 0444 /opt/aperture/*.mjs

USER node
WORKDIR /home/node/work
ENTRYPOINT ["/usr/bin/tini", "--", "node", "/opt/aperture/entrypoint.mjs"]
