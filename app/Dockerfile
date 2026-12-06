# One image, several entrypoints:
#   python -m ccl.gridsim   field zone: grid simulation + IEC 104 RTUs
#   python -m ccl.fe        control zone: SCADA front-end (104 master, historian writer, alarms)
#   python -m ccl.gridapps  control zone: EMS (state estimation, N-1) + ADMS (FLISR)
#   python -m ccl.hmi       DMZ: read-only web HMI
ARG BASE=docker.io/library/python:3.12-slim
FROM ${BASE}
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1 MPLCONFIGDIR=/tmp HOME=/tmp
WORKDIR /srv
COPY requirements.txt .
# dependencies first: this layer is reused by every app version (fast patch builds)
RUN pip install --no-cache-dir -r requirements.txt && python -c "import pandapower"
# OS security patches as their own layer; bump OS_PATCH_LEVEL to pull in new fixes (M7)
ARG OS_PATCH_LEVEL=2026-12-06
RUN if [ "$OS_PATCH_LEVEL" != none ]; then apt-get update && apt-get -y --no-install-recommends upgrade \
      && rm -rf /var/lib/apt/lists/* && echo "$OS_PATCH_LEVEL" > /etc/os-patch-level; fi
ARG APP_VERSION=v1
ENV APP_VERSION=${APP_VERSION}
COPY ccl ./ccl
RUN python -m compileall -q ccl && useradd -u 10001 -r -M app
USER 10001
LABEL org.opencontainers.image.title="ccl-app" org.opencontainers.image.description="Grid control centre lab app"
