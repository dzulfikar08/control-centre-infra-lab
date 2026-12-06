FROM docker.io/library/python:3.12-slim
RUN apt-get update && apt-get install -y --no-install-recommends git && rm -rf /var/lib/apt/lists/* \
 && useradd -u 10002 -r -m git && mkdir -p /srv/git && chown git /srv/git
COPY server.py /srv/server.py
USER 10002
RUN git config --global http.receivepack true && git config --global safe.directory '*'
EXPOSE 8000
CMD ["python", "/srv/server.py"]
