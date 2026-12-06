# The variant pre-recovery of tests/boot/data-disk.sh (r7): the image under
# test with the scripts of the last release before the recovery passphrase
# and its copies (develop at e6da0c6, before #239: disks,
# kamerplanter-update, env.sh, features and kamerplanter-config.service,
# which know the backup disk but not recovery/ at its top), as an older
# release that finds a backup disk the copies were written to
# (spec/distribution-requirements/ E20; §7 of the plan of #232). The build
# context is the directory the workflow vm-tests.yml fetches them into,
# rootfs/ in it laid out as the image's /. VERSION is above the release that
# wrote the copies, so that the release marker of the data disk does not
# refuse it (E13).
ARG BASE=localhost/kamerplanter-appliance:poc
FROM ${BASE}
ARG VERSION=1.2.0
LABEL org.opencontainers.image.version="${VERSION}"
COPY rootfs/ /
RUN echo pre-recovery >/usr/share/kamerplanter/test-variant \
    && ! grep -q recovery_record /usr/lib/kamerplanter/env.sh \
    && ! grep -q 'recovery refresh' /usr/lib/systemd/system/kamerplanter-config.service
RUN bootc container lint
