# Phiên bản image phải khớp phiên bản pip `playwright` bên dưới.
FROM mcr.microsoft.com/playwright/python:v1.49.1-noble
WORKDIR /srv
RUN pip install --no-cache-dir fastapi "uvicorn[standard]" playwright==1.49.1
COPY app ./app
EXPOSE 8000
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
