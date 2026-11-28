# Fixtures de Agy (#38)

Sintéticos: ids, PID y horas inventados. Reproducen la forma de lo que Codex observó en dos corridas headless
autorizadas de agy 1.5.19 (2026-11-28, modelo `gemini-4-carbon-medium`), sin copiar datos de esas corridas:

- `solo.json`: una conversación. Una sola marca de `SessionStart`, y el `conversation_id` de la salida JSON del
  proceso (`--output-format json`, llega al final) es el de esa marca.
- `con-hijo.json`: el padre llama a `invoke_subagent` y aparece un segundo `SessionStart` con otro
  `conversationId`, el mismo PID y los mismos campos. La salida del proceso trae el del padre.
- `init` (en los dos): el evento inicial de `--output-format stream-json`, con `conversation_id` arriba, según la
  documentación de headless. **No está medido en vivo**: falta la tercera corrida.

No cubren el modo interactivo.
