FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

WORKDIR /app

COPY requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir -r /tmp/requirements.txt \
    && groupadd --gid 10001 demo \
    && useradd --uid 10001 --gid demo --create-home demo

COPY . /app/demo
RUN chown -R demo:demo /app

USER demo
WORKDIR /app/demo

CMD ["python", "00_check.py"]
