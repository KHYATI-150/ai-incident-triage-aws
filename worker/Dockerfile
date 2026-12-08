FROM python:3.12-slim

WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY worker.py .

RUN useradd --create-home appuser
USER appuser

# -u = unbuffered, so log lines reach CloudWatch immediately
CMD ["python", "-u", "worker.py"]
