FROM alpine:3.22
RUN adduser -D -H -u 10001 web
COPY site/ /srv/site/
USER 10001
EXPOSE 8080
CMD ["httpd", "-f", "-p", "8080", "-h", "/srv/site"]
