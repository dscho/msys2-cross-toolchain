FROM fedora:44 AS build
RUN dnf -y install --setopt=install_weak_deps=False \
	bison cpio file flex gcc gcc-c++ gmp-devel libmpc-devel make mpfr-devel \
	patch python3 rpm-build texinfo xz-devel zlib-devel && dnf clean all
COPY build.sh /usr/local/bin/build-msys-cross-compiler
ARG ARCH
RUN bash build-msys-cross-compiler "$ARCH"

FROM scratch
COPY --from=build /work/rpms/ /
