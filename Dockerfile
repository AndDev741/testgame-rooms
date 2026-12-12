# The rooms' server of Test Game's online play: the official Godot build, headless, running main.gd.
# Godot needs only glibc on Linux (the display and sound libraries are opened only when used), so a slim Debian
# is enough. Its user data goes to /tmp, which must be writable (an emptyDir in the cluster): without one Godot
# crashes at start.

FROM debian:trixie-slim AS godot
ARG GODOT_VERSION=4.7-stable
# From the release's SHA512-SUMS.txt (github.com/godotengine/godot/releases/tag/4.7-stable).
ARG GODOT_SHA512=b639ca9c1ddea39bb3df89bd5283a51ca6047467abe6b25e9436566f2b2082ede633025073989ecf39c7d5d3c2493d80ea13e3af6dd5e261bbf89e462d6d2214
RUN apt-get update \
	&& apt-get install -y --no-install-recommends ca-certificates curl unzip \
	&& rm -rf /var/lib/apt/lists/*
RUN curl -fsSL -o /tmp/godot.zip \
		"https://github.com/godotengine/godot/releases/download/${GODOT_VERSION}/Godot_v${GODOT_VERSION}_linux.x86_64.zip" \
	&& echo "${GODOT_SHA512}  /tmp/godot.zip" | sha512sum -c - \
	&& unzip -q /tmp/godot.zip -d /tmp \
	&& install -m 0755 "/tmp/Godot_v${GODOT_VERSION}_linux.x86_64" /usr/local/bin/godot

FROM debian:trixie-slim
# Links the package on ghcr to its repository.
LABEL org.opencontainers.image.source=https://github.com/anddev741/testgame-rooms
# tini as PID 1: Godot there would ignore SIGTERM (the kernel gives PID 1 no default action), and every stop
# would wait out the grace period.
RUN apt-get update \
	&& apt-get install -y --no-install-recommends tini \
	&& rm -rf /var/lib/apt/lists/* \
	&& groupadd --system --gid 10001 rooms \
	&& useradd --system --uid 10001 --gid 10001 --home-dir /tmp --shell /usr/sbin/nologin rooms
COPY --from=godot /usr/local/bin/godot /usr/local/bin/godot
WORKDIR /app
COPY project.godot main.gd signaling_server.gd smoke.gd ./
USER 10001:10001
ENV HOME=/tmp XDG_DATA_HOME=/tmp PORT=9080
EXPOSE 9080
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["godot", "--headless", "--path", "/app", "-s", "res://main.gd"]
