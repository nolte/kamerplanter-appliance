# The variant pre-switch of tests/boot/data-disk.sh (d16): the image under
# test with the scripts of the last release before the switch of the data
# disk (disks, kamerplanter-update, env.sh and features, which know data
# disks but not the switch), as an older release that finds the disks a
# switch left (spec/distribution-requirements/ E18). The build context is the
# directory the workflow vm-tests.yml fetches them into, rootfs/ in it laid
# out as the image's /. VERSION is above the release that switched, so that
# the release marker of the data disk does not refuse it (E13).
ARG BASE=localhost/kamerplanter-appliance:poc
FROM ${BASE}
ARG VERSION=1.2.0
LABEL org.opencontainers.image.version="${VERSION}"
COPY rootfs/ /
RUN echo pre-switch >/usr/share/kamerplanter/test-variant \
    && ! grep -qx data-disk-switch /usr/lib/kamerplanter/features
RUN bootc container lint
