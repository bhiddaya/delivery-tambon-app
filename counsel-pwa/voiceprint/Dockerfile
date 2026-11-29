FROM python:3.11-slim
# sherpa-onnx ไม่มีรุ่นสำหรับ Alpine (musl) จึงแยกบริการนี้ออกจาก counsel-pwa (node:22-alpine)
RUN pip install --no-cache-dir sherpa-onnx==2.0.3 numpy
# โมเดลเดียวกับ NOVA บน PC (CAM++ 3D-Speaker VoxCeleb 16 kHz, ~29.6 MB)
ADD --chmod=644 https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx /model/campplus.onnx
RUN chmod -R a+rX /model
COPY server.py /app/server.py
USER nobody
CMD ["python", "/app/server.py"]
