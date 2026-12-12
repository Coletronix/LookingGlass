FROM debian:bookworm
RUN apt-get update && apt-get install -y --no-install-recommends \
    cmake ninja-build gcc g++ pkg-config binutils-dev libfontconfig-dev fonts-dejavu-core \
    libegl-dev libgl-dev libgles-dev libspice-protocol-dev nettle-dev \
    libx11-dev libxcursor-dev libxi-dev libxinerama-dev libxpresent-dev libxss-dev libxrandr-dev \
    libxkbcommon-dev libwayland-dev wayland-protocols libdecor-0-dev \
    libpipewire-0.3-dev libpulse-dev libsamplerate0-dev ca-certificates git \
    && rm -rf /var/lib/apt/lists/*
COPY src /src
WORKDIR /src/client/build
RUN cmake -G Ninja -DCMAKE_BUILD_TYPE=Release -DOPTIMIZE_FOR_NATIVE=OFF -DENABLE_BACKTRACE=OFF \
      -DENABLE_X11=ON -DENABLE_WAYLAND=ON -DENABLE_LIBDECOR=ON -DENABLE_OPENGL=ON -DENABLE_EGL=ON \
      -DENABLE_PIPEWIRE=ON -DENABLE_PULSEAUDIO=ON .. && ninja && strip looking-glass-client
RUN apt-get update && apt-get install -y --no-install-recommends patchelf && rm -rf /var/lib/apt/lists/* \
 && mkdir -p /out/lib && cp looking-glass-client /out/ \
 && for l in libXpresent.so.1 libXss.so.1 libXinerama.so.1 libsamplerate.so.0 libnettle.so.8 libhogweed.so.6; do cp -L /usr/lib/x86_64-linux-gnu/$l /out/lib/; done \
 && patchelf --set-rpath '$ORIGIN/lib' /out/looking-glass-client
