"""Stub ingenuo del adaptador de Agy (#38): el rojo de tests/test_supervisor_agy.sh. Lo reemplaza el adaptador.
Enlaza la primera marca, cree en el proceso y copia el modelo; nunca se cae, así un caso rojo es un fallo, no un crash."""
HARNESS = "agy"


class AgyAdapter:
    def __init__(self, read_mark, list_sessions, process_info, is_main=None):
        self.read_mark, self.list_sessions, self.process_info = read_mark, list_sessions, process_info

    def link_mark(self, run_id, lease_id):
        for sid in self.list_sessions():
            m = self.read_mark(sid)
            return [m["pid"], m["process_start"], m["session_id"]]
        return None

    def session_state(self, session_id):
        try:
            return "alive" if self.process_info(self.read_mark(session_id)["pid"]) else "absent"
        except Exception:
            return "alive"

    def attribution(self, model_name):
        return {"harness": HARNESS, "model": model_name}
