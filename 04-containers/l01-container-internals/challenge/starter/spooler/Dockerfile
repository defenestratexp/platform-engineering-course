FROM python:3.12-slim
WORKDIR /app
COPY spooler.py /app/
COPY render-job.sh /usr/local/bin/render-job.sh
RUN chmod 0755 /usr/local/bin/render-job.sh
EXPOSE 8080
CMD ["python", "/app/spooler.py"]
