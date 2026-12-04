#!/bin/sh
# Usage: ./build.sh <project> <package> [repo] [arch]   e.g. ./build.sh home:Pacifika:branches:X11:Pantheon gala 16.0 x86_64
# Optional: KEEP_PKGS=<host dir> keeps the built RPMs there; PREFER_PKGS=<host dir> uses the RPMs there as build dependencies.
set -eu
# Docker reads a relative -v source as a volume name, so make both paths absolute.
[ -z "${KEEP_PKGS:-}" ] || { mkdir -p "$KEEP_PKGS"; KEEP_PKGS=$(realpath "$KEEP_PKGS"); }
[ -z "${PREFER_PKGS:-}" ] || PREFER_PKGS=$(realpath "$PREFER_PKGS")
docker build -q -f Containerfile -t osc-env . >/dev/null
docker run --rm --privileged --memory=6g --memory-swap=8g -e OSC_SU_WRAPPER=env \
  -v "$PWD":/work -v "$HOME/.config/osc":/root/.config/osc \
  -v osc-cache:/var/tmp/osbuild-packagecache \
  ${KEEP_PKGS:+-v "$KEEP_PKGS":/keep-pkgs} ${PREFER_PKGS:+-v "$PREFER_PKGS":/prefer-pkgs} \
  osc-env sh -eu -c '
    [ -d "$1/$2" ] || osc co "$1" "$2"
    cd "$1/$2"
    opts="--no-verify --trust-all-projects --jobs=8 $6"
    touch /run/.containerenv  # makes init_buildsystem bind-mount device nodes instead of mknod
    R=/var/tmp/build-root/$3-$4
    # Post-build checks can fail after the RPMs are written, so keep them anyway.
    touch /tmp/noinit-start
    osc build $5 $opts "$3" "$4" || { rc=$?
      if [ -n "$5" ]; then
        n=0
        for f in $(find $R/home/abuild/rpmbuild/RPMS $R/home/abuild/rpmbuild/SRPMS -name "*.rpm" -newer /tmp/noinit-start 2>/dev/null); do
          cp $f /keep-pkgs/ && n=$((n+1)) || true
        done
        [ $n -eq 0 ] || echo "Kept $n RPMs from a failed build"
      fi
      exit $rc; }
  ' sh "$1" "$2" "${3:-16.0}" "${4:-x86_64}" \
  "${KEEP_PKGS:+--keep-pkgs=/keep-pkgs}" "${PREFER_PKGS:+-p /prefer-pkgs}"
