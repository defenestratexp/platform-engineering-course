# A stand-in for a real tool image (terraform, kubectl, ...): tiny, offline, and it reports
# exactly what it was run with. setup.sh builds it as toolenv-test/fake:1.0.0, :1.1.0, :latest.
FROM busybox:1.36
ARG FAKE_VERSION=1.0.0
ENV FAKE_VERSION=$FAKE_VERSION
COPY fake.sh /usr/local/bin/fake
RUN for t in terraform kubectl aws; do ln -s /usr/local/bin/fake /usr/local/bin/$t; done
