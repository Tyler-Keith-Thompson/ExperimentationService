"""Tests of tools/load-gate: which commands it holds, when it lets them through, and the hook's I/O."""

import importlib.machinery
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

RUNFILES = os.getcwd()
GATE = os.path.join(RUNFILES, "tools", "load-gate")

loader = importlib.machinery.SourceFileLoader("load_gate", GATE)
specification = importlib.util.spec_from_loader("load_gate", loader)
load_gate = importlib.util.module_from_spec(specification)
loader.exec_module(load_gate)


class FakeMachine:
    """A clock that sleeping advances, and a load average read from a list as time passes."""

    def __init__(self, loads, now=1_000_000.0):
        self.now = now
        self.loads = list(loads)

    def clock(self):
        return self.now

    def sleep(self, seconds):
        self.now += seconds

    def load(self):
        return self.loads.pop(0) if len(self.loads) > 1 else self.loads[0]


class HeavyTests(unittest.TestCase):
    def test_builds_and_tests_are_heavy(self):
        commands = [
            "bazel test //...",
            "bazel build //Sources/Greetings",
            "bazel --output_base=/tmp/x test --config=release //...",
            "perl -e 'alarm 1800; exec @ARGV' bazel test //Tests/GreetingsTests",
            "cd Benchmarks && swift build -c release",
            "swift test --parallel",
            "xcodebuild -scheme App test",
            "docker build -t app .",
            "just test",
            "just test-one //Tests/GreetingsTests",
            "just mutate Greetings --all",
            "git status && just spm-test",
            "kanban checks PT-1 -- just test",
        ]
        for command in commands:
            with self.subTest(command=command):
                self.assertTrue(load_gate.is_heavy(command))

    def test_other_commands_are_light(self):
        commands = [
            "git status",
            "bazel query 'rdeps(//Tests/..., //Sources/X)'",
            "bazel shutdown",
            "bazel info output_base",
            "just modules",
            "just resolve",
            "just --list",
            "ls bazel-testlogs",
            "grep -n 'swift build' README.md",
            "python3 scripts/modules.py",
        ]
        for command in commands:
            with self.subTest(command=command):
                self.assertFalse(load_gate.is_heavy(command))


class GateTests(unittest.TestCase):
    def setUp(self):
        self.state = tempfile.mkdtemp(dir=os.environ.get("TEST_TMPDIR"))

    def tearDown(self):
        shutil.rmtree(self.state, ignore_errors=True)

    def gate(self, machine, max_load=1.0, spacing=20, max_wait=600):
        return load_gate.Gate(self.state, max_load, spacing, max_wait,
                              clock=machine.clock, load=machine.load, sleep=machine.sleep)

    def test_an_idle_machine_lets_a_command_through_at_once(self):
        machine = FakeMachine([0.2])

        actual = self.gate(machine).wait()

        self.assertEqual(actual, 0)

    def test_a_busy_machine_holds_the_command_until_the_load_falls(self):
        machine = FakeMachine([2.0, 1.5, 1.2, 0.9])
        expected = 3 * load_gate.POLL_SECONDS

        actual = self.gate(machine).wait()

        self.assertEqual(actual, expected)

    def test_a_load_at_the_limit_passes(self):
        machine = FakeMachine([1.0])

        actual = self.gate(machine).wait()

        self.assertEqual(actual, 0)

    def test_a_second_command_waits_out_the_spacing_after_the_first(self):
        machine = FakeMachine([0.1])
        self.gate(machine).wait()
        expected = 20

        actual = self.gate(machine).wait()

        self.assertEqual(actual, expected)

    def test_a_command_after_the_spacing_starts_at_once(self):
        machine = FakeMachine([0.1])
        self.gate(machine).wait()
        machine.now += 21

        actual = self.gate(machine).wait()

        self.assertEqual(actual, 0)

    def test_a_machine_that_stays_busy_lets_the_command_through_after_the_maximum_wait(self):
        machine = FakeMachine([8.0])
        expected = 60

        actual = self.gate(machine, max_wait=60).wait()

        self.assertEqual(actual, expected)

    def test_an_unreadable_stamp_counts_as_no_earlier_admission(self):
        with open(os.path.join(self.state, "last-admission"), "w") as file:
            file.write("not a time\n")
        machine = FakeMachine([0.1])

        actual = self.gate(machine).wait()

        self.assertEqual(actual, 0)


class MaxWaitTests(unittest.TestCase):
    # Hook inputs as Claude Code sends them, trimmed: a subagent's alone carries agent_id and
    # agent_type.
    MAIN_THREAD = {"session_id": "s", "hook_event_name": "PreToolUse", "tool_name": "Bash",
                   "tool_input": {"command": "just test"}}
    SUBAGENT = {**MAIN_THREAD, "agent_id": "a5342817fed530950", "agent_type": "general-purpose"}

    def max_wait(self, payload, **environment):
        saved = {name: value for name, value in os.environ.items() if name.startswith("LOAD_GATE")}
        for name in saved:
            del os.environ[name]
        os.environ.update(environment)
        try:
            return load_gate.max_wait(payload)
        finally:
            for name in environment:
                del os.environ[name]
            os.environ.update(saved)

    def test_a_main_threads_command_waits_up_to_ten_minutes(self):
        expected = 600

        actual = self.max_wait(self.MAIN_THREAD)

        self.assertEqual(actual, expected)

    def test_a_subagents_command_waits_under_its_five_minute_cache(self):
        expected = 240

        actual = self.max_wait(self.SUBAGENT)

        self.assertEqual(actual, expected)

    def test_each_limit_takes_its_own_setting(self):
        expected = (900, 120)

        actual = (self.max_wait(self.MAIN_THREAD, LOAD_GATE_MAX_WAIT="900", LOAD_GATE_SUBAGENT_MAX_WAIT="120"),
                  self.max_wait(self.SUBAGENT, LOAD_GATE_MAX_WAIT="900", LOAD_GATE_SUBAGENT_MAX_WAIT="120"))

        self.assertEqual(actual, expected)

    def test_a_subagent_never_waits_longer_than_the_overall_limit(self):
        expected = 60

        actual = self.max_wait(self.SUBAGENT, LOAD_GATE_MAX_WAIT="60")

        self.assertEqual(actual, expected)

    def test_input_without_agent_fields_is_a_main_threads(self):
        expected = 600

        actual = self.max_wait({"tool_input": {"command": "just test"}, "agent_id": ""})

        self.assertEqual(actual, expected)


class HookTests(unittest.TestCase):
    def setUp(self):
        self.state = tempfile.mkdtemp(dir=os.environ.get("TEST_TMPDIR"))

    def tearDown(self):
        shutil.rmtree(self.state, ignore_errors=True)

    def run_gate(self, stdin, **environment):
        # The caller's own LOAD_GATE settings (LOAD_GATE=off, say) would change what the gate
        # does, so each test starts from none and sets only its own.
        inherited = {name: value for name, value in os.environ.items()
                     if not name.startswith("LOAD_GATE")}
        env = dict(inherited, LOAD_GATE_STATE=self.state, **environment)
        return subprocess.run([sys.executable, "-I", GATE], input=stdin, capture_output=True,
                              text=True, env=env, timeout=60)

    def test_a_heavy_command_on_an_idle_machine_passes_silently(self):
        hook = json.dumps({"tool_name": "Bash", "tool_input": {"command": "bazel test //..."}})

        actual = self.run_gate(hook, LOAD_GATE_MAX_LOAD="1000000")

        self.assertEqual((actual.returncode, actual.stdout), (0, ""))
        self.assertTrue(os.path.exists(os.path.join(self.state, "last-admission")))

    def test_a_held_command_reports_the_wait(self):
        hook = json.dumps({"tool_name": "Bash", "tool_input": {"command": "just test"}})

        actual = self.run_gate(hook, LOAD_GATE_MAX_LOAD="-1", LOAD_GATE_MAX_WAIT="1")

        self.assertEqual(actual.returncode, 0)
        output = json.loads(actual.stdout)["hookSpecificOutput"]
        self.assertEqual(output["hookEventName"], "PreToolUse")
        self.assertIn("held this command", output["additionalContext"])

    def test_a_subagents_command_is_let_through_at_its_own_limit(self):
        hook = json.dumps({"tool_name": "Bash", "tool_input": {"command": "just test"},
                           "agent_id": "a5342817fed530950", "agent_type": "general-purpose"})

        actual = self.run_gate(hook, LOAD_GATE_MAX_LOAD="-1", LOAD_GATE_SUBAGENT_MAX_WAIT="1")

        self.assertEqual(actual.returncode, 0)
        self.assertIn("held this command", json.loads(actual.stdout)["hookSpecificOutput"]["additionalContext"])

    def test_a_light_command_is_never_held(self):
        hook = json.dumps({"tool_name": "Bash", "tool_input": {"command": "git status"}})

        actual = self.run_gate(hook, LOAD_GATE_MAX_LOAD="-1")

        self.assertEqual((actual.returncode, actual.stdout), (0, ""))
        self.assertFalse(os.path.exists(os.path.join(self.state, "last-admission")))

    def test_turned_off_it_holds_nothing(self):
        hook = json.dumps({"tool_name": "Bash", "tool_input": {"command": "bazel test //..."}})

        actual = self.run_gate(hook, LOAD_GATE="off", LOAD_GATE_MAX_LOAD="-1")

        self.assertEqual((actual.returncode, actual.stdout), (0, ""))

    def test_input_that_isnt_a_hook_payload_passes(self):
        actual = self.run_gate("not json")

        self.assertEqual((actual.returncode, actual.stdout), (0, ""))


if __name__ == "__main__":
    unittest.main()
