# Fixtures de Agy (#38)

Sintéticos: ids, PID y horas inventados. Reproducen la forma de lo que Codex observó en tres corridas headless
aisladas que autorizó Lautaro, con agy 1.5.19 y el modelo `gemini-4-carbon-medium` (2026-11-28 y 2026-11-29),
sin copiar datos de esas corridas:

- `solo.json`: una conversación. Una sola marca de `SessionStart`, y el `conversation_id` de la salida JSON del
  proceso (`--output-format json`, `output_json`, llega al final) es el de esa marca.
- `con-hijo.json`: el padre llama a `invoke_subagent` y aparece un segundo `SessionStart` con otro
  `conversationId`, el mismo PID (el PPID de los dos hooks es el agy lanzado) y los mismos campos. La salida
  del proceso trae el id del padre.
- `stream` (en los dos): las líneas del stdout de `--output-format stream-json`. La primera es el evento
  `{"event": "init", "conversation_id": …}`. En la tercera corrida (con un subagente de lectura) el `init`
  llegó 64,4 ms antes del `SessionStart` del padre y unos 6 s antes del del hijo, y su id coincidió con el del
  padre y con el del `result`, no con el del hijo.

No cubren el modo interactivo.
