FROM python:3.12-slim

WORKDIR /app
COPY ykt_cloud.py /app/

# 配置通过挂载或环境变量 YKT_CONFIG 提供
VOLUME ["/data"]
CMD ["python", "ykt_cloud.py", "--config", "/data/config.json", "--interval", "15"]
