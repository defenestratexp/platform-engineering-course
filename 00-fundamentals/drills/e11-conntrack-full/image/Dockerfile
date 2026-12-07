FROM alpine:3.20
RUN apk add --no-cache iptables conntrack-tools python3 iproute2 procps
COPY rates.py pool.py checkout.py entrypoint.sh /srv/
ENTRYPOINT ["sh", "/srv/entrypoint.sh"]
