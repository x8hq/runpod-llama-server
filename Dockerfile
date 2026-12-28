FROM ghcr.io/ggml-org/llama.cpp:server-cuda12-b13235@sha256:e36af9f4b2da432c19593c89b6f2dae927e031752a4adb4febc401a0631e0390

COPY image/requirements.txt /requirements.txt

RUN apt-get update \
    && apt-get install -y --no-install-recommends python3-venv mawk \
    && python3 -m venv /opt/downloader \
    && /opt/downloader/bin/pip install --no-cache-dir --require-hashes -r /requirements.txt \
    && ln -s /opt/downloader/bin/hf /usr/local/bin/hf \
    && rm -rf /var/lib/apt/lists/*

COPY image/log.awk /log.awk
COPY image/start.sh /start.sh
RUN chmod +x /start.sh

ARG MODEL=qwen4
COPY models/${MODEL}.env /model.env

ENTRYPOINT ["/start.sh"]
