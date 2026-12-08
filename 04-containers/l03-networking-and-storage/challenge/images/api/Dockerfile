FROM python:3.12-slim
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin notes \
 && mkdir -p /var/lib/notes && chown 10001:10001 /var/lib/notes
WORKDIR /app
COPY api.py /app/
ENV NOTES_DIR=/var/lib/notes
USER 10001:10001
EXPOSE 8080
CMD ["python", "/app/api.py"]
