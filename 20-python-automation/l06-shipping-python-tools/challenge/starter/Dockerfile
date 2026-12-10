FROM python:3.12
WORKDIR /app
COPY . .
RUN pip install kubernetes
CMD ["python", "podreaper.py"]
