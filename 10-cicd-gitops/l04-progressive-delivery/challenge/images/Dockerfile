# The checkout service, as built by CI. Each version serves its own health report at
# /status.json: a stand-in for the error rate a metrics system would show for it.
FROM busybox:1.37.0
ARG VERSION
ARG ERROR_RATE
RUN mkdir -p /www \
 && echo "checkout $VERSION" > /www/index.html \
 && printf '{"version":"%s","errorRate":%s}\n' "$VERSION" "$ERROR_RATE" > /www/status.json
EXPOSE 8080
CMD ["httpd", "-f", "-p", "8080", "-h", "/www"]
