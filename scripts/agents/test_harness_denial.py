"""Defensive denial checks for human-only BK commands (#37), with fictitious data.

Only commands the hook already blocks are asserted here, so these pass on main. Cases that are
not decided yet (`bk --dry-run say`, a script that contains `bk say`, `python3 -c`) are NOT
asserted: they need a design decision first (see #37, #45, #57).
"""
import json
import os
import subprocess
import sys
import unittest

AQUI = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, AQUI)
from guardrails import motivo  # noqa: E402

GUARDRAILS = os.path.join(AQUI, "guardrails.py")


def frena(comando):
    return motivo(comando, rama_actual=lambda cwd: "claude/37-ficticio", es_tag=lambda n, cwd: False)


class BkHumanoSolo(unittest.TestCase):
    """bk approve / bk supervisor approve|cancel: denied when typed directly or wrapped. bk say: denied only detached
    (#145: typed directly, bk itself lets an agent send marked messages and nothing the person decides)."""

    def assertNiega(self, comando):
        m = frena(comando)
        self.assertIsNotNone(m, f"debería negar: {comando}")
        self.assertIn("human-only BK command", m, comando)

    def test_approve_directo(self):
        self.assertNiega("bk approve tarea-ficticia-1")

    def test_say_directo_pasa(self):
        self.assertIsNone(frena("bk say ticket-ficticio-1 'hola'"))
        self.assertIsNone(frena("sh -c 'bk say tarea-ficticia-1 x'"))

    def test_supervisor_approve_y_cancel(self):
        self.assertNiega("bk supervisor approve lease-ficticio-1")
        self.assertNiega("bk supervisor cancel lease-ficticio-1")

    def test_con_cuenta_antes_del_subcomando(self):
        self.assertNiega("bk --account cuenta-ficticia approve tarea-ficticia-1")

    def test_envoltorios_de_shell(self):
        self.assertNiega("bash -c \"bk approve tarea-ficticia-1\"")
        self.assertNiega("(bk approve tarea-ficticia-1)")
        self.assertNiega("env bk approve tarea-ficticia-1")

    def test_proceso_desacoplado(self):
        self.assertNiega("nohup bk approve tarea-ficticia-1 >/dev/null 2>&1 &")
        self.assertNiega("nohup bk say tarea-ficticia-1 x >/dev/null 2>&1 &")
        self.assertNiega("bk say tarea-ficticia-1 x &")


class Hook(unittest.TestCase):
    """The hook process itself: exit 2 and a message that names the human terminal."""

    def ejecuta(self, comando):
        entrada = {"tool_name": "Bash", "tool_input": {"command": comando}, "cwd": AQUI}
        return subprocess.run([sys.executable, GUARDRAILS], input=json.dumps(entrada), text=True,
                              capture_output=True, timeout=30)

    def test_bk_approve_frena_con_exit_2(self):
        r = self.ejecuta("bk approve tarea-ficticia-1")
        self.assertEqual(r.returncode, 2, r.stderr)
        self.assertIn("separate human terminal", r.stderr)

    def test_comando_comun_pasa_con_exit_0(self):
        r = self.ejecuta("git status --short")
        self.assertEqual(r.returncode, 0, r.stderr)


if __name__ == "__main__":
    unittest.main()
