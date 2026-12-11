# Makefile — convenience wrapper around build.sh.
#
#   make          build (x86 -> arm64 cross by default; native on the Pi)
#   make deb      build + assemble llama-cpp-vulkan_<ver>_arm64.deb
#   make clean    remove build artifacts (build/sysroot kept)
#
# Pass overrides as env: REF=v1.2.0 make deb   (see build.sh --help)
# Everything generated lives under build/: src/ (clone), sysroot/ (shared),
# out/ (artifacts), toolchain cmake.

.PHONY: all deb clean

all:
	@./build.sh

deb:
	@./build.sh --deb

clean:
	@./build.sh --clean
