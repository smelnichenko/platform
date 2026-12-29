# Hindsight's API image (the agents' long-term memory, ops plan 138) with our own pinned Claude Code.
#
# Hindsight's `claude-code` LLM provider calls the Claude Agent SDK, which starts the `claude` program for every model
# call. The SDK takes the copy bundled in its own package first
# (claude_agent_sdk/_bundled/claude; upstream's image 1.4.1 carries Claude Code 2.1.301 there, with SDK 0.2.168) and
# looks on PATH only when that file is missing; Hindsight passes it no path. So a `claude` on PATH alone would never
# run: the bundled path is pointed at ours.
#
# The upstream image, by tag and digest (the multi-platform index; the same digest at ghcr.io/vectorize-io/hindsight-api).
# Its user (hindsight, UID 1000), its command (/app/start-all.sh), its work directory and its environment are kept:
# nothing below sets them anew but the user, said again so that the image's own last word on it is in this file.
# hindsight-api 1.4.1, by its digest alone (the index digest, the same on ghcr.io/vectorize-io)
FROM images.hindsight.ai/hindsight-api@sha256:1725126377c91ae634eb2cdac6056f9344402780e89bbbc1b05b9df11b2b70fc AS hindsight

# Claude Code 2.1.352, npm's `stable` tag on 2026-12-29 (`latest` was 2.1.358): the program itself, from the platform
# package the npm package installs on linux x64 with glibc (@anthropic-ai/claude-code-linux-x64). No Node, no npm: the
# package holds one self-contained program. The SHA-256 is of the tarball, whose SHA-512 is the registry's own
# (dist.integrity sha512-vQxyky4iTGbBPk9U8I4LGM7TR7M2pqfxhuMtGp5naZCjBB6nPeCOs61EgMmPrcGwq89/Q9EjNnOV9U1rCVWzBQ==).
# A new version changes the three places together: the URL, the checksum, and this comment.
FROM hindsight AS claude-code
ADD --chmod=0644 --checksum=sha256:aa6c5fe617c96991641336efaa28c37f302a8cd4ea30b7b2c1fae20c0932b2b6 \
    https://registry.npmjs.org/@anthropic-ai/claude-code-linux-x64/-/claude-code-linux-x64-2.1.352.tgz \
    /tmp/claude-code.tgz
RUN tar -xzf /tmp/claude-code.tgz -C /tmp package/claude

FROM hindsight
# root's file, on PATH: the service's user runs it and cannot change it
COPY --from=claude-code --chown=root:root --chmod=0755 /tmp/package/claude /usr/local/bin/claude
# the SDK's own copy gives way to it (the directory is the service user's, as upstream copied the environment in)
RUN ln -sf /usr/local/bin/claude /app/api/.venv/lib/python3.11/site-packages/claude_agent_sdk/_bundled/claude
USER hindsight
