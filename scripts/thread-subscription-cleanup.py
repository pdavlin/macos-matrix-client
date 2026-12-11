#!/usr/bin/env python3
"""Unfollow the threads that an SDK bug followed for you (MATRIX-286).

Until MATRIX-286, Round let matrix-rust-sdk follow a thread (an MSC4306
automatic subscription) for every new reply that the room's push rules made
notify (upstream issue #6735). In an All Messages room or a DM that is every
reply, so the account follows threads it never took part in, and the server
pushes their replies.

This script lists the account's thread subscriptions (MSC4308) and finds the
automatic ones where the account:
  - did not send the root or any reply, and
  - is not mentioned in the root or any reply (m.mentions user_ids, an
    @room mention, or the user ID in the body).

A manual subscription (Follow Thread, or a reply from Round after MATRIX-286)
is never touched. An encrypted event hides its mentions from the server, so
a thread with an encrypted event counts as "mention unknown" and is kept,
unless --include-encrypted is given.

The default is a dry run: it changes nothing. With --apply it asks once, then
unsubscribes each candidate (DELETE .../subscription). An unsubscription
stops the thread's push on every device. A later reply of the account or a
new mention follows the thread again.

Environment:
  MATRIX_HOMESERVER    the client API base URL, for example
                       https://davlin-matrix.exe.xyz
  MATRIX_ACCESS_TOKEN  an access token of the account. Never pass it on the
                       command line.

Usage:
  scripts/thread-subscription-cleanup.py                 # dry run
  scripts/thread-subscription-cleanup.py --apply         # asks, then unfollows
  scripts/thread-subscription-cleanup.py --self-test     # rule tests, no network
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass, field

LIST_PATH = "/_matrix/client/unstable/io.element.msc4308/thread_subscriptions"
SUBSCRIPTION_PATH = "/_matrix/client/unstable/io.element.msc4306/rooms/{room}/thread/{root}/subscription"
RELATIONS_PATH = "/_matrix/client/v1/rooms/{room}/relations/{root}/m.thread"
EVENT_PATH = "/_matrix/client/v3/rooms/{room}/event/{event}"
NAME_PATH = "/_matrix/client/v3/rooms/{room}/state/m.room.name/"
WHOAMI_PATH = "/_matrix/client/v3/account/whoami"


@dataclass
class ThreadFacts:
    """What the server shows of one thread: its root and its replies."""

    room_id: str
    root_id: str
    automatic: bool
    events: list[dict] = field(default_factory=list)


@dataclass
class Verdict:
    keep: bool
    reason: str


def mentions(event: dict, user_id: str) -> bool | None:
    """Whether a cleartext event mentions the user. None if it is encrypted."""
    if event.get("type") == "m.room.encrypted":
        return None
    content = event.get("content") or {}
    declared = content.get("m.mentions")
    if isinstance(declared, dict):
        if user_id in (declared.get("user_ids") or []) or declared.get("room") is True:
            return True
    for key in ("body", "formatted_body"):
        text = content.get(key)
        if isinstance(text, str) and (user_id in text or "@room" in text):
            return True
    return False


def judge(thread: ThreadFacts, user_id: str, include_encrypted: bool) -> Verdict:
    """The cleanup rule for one subscription."""
    if not thread.automatic:
        return Verdict(True, "manual subscription")
    if not thread.events:
        return Verdict(True, "thread not readable")
    if any(event.get("sender") == user_id for event in thread.events):
        return Verdict(True, "you posted in it")
    found = [mentions(event, user_id) for event in thread.events]
    if any(value is True for value in found):
        return Verdict(True, "you are mentioned")
    if any(value is None for value in found) and not include_encrypted:
        return Verdict(True, "encrypted: mention unknown")
    return Verdict(False, "never posted, never mentioned")


class Server:
    def __init__(self, base_url: str, token: str) -> None:
        self.base_url = base_url.rstrip("/")
        self.token = token

    def request(self, method: str, path: str, query: dict | None = None) -> dict:
        url = self.base_url + path
        if query:
            url += "?" + urllib.parse.urlencode(query)
        request = urllib.request.Request(url, method=method)
        request.add_header("Authorization", f"Bearer {self.token}")
        request.add_header("User-Agent", "round-thread-cleanup")
        with urllib.request.urlopen(request, timeout=30) as response:
            body = response.read()
        return json.loads(body) if body else {}

    def whoami(self) -> str:
        return self.request("GET", WHOAMI_PATH)["user_id"]

    def subscriptions(self) -> list[tuple[str, str, bool]]:
        """Every current subscription: (room ID, root ID, automatic)."""
        result: list[tuple[str, str, bool]] = []
        token: str | None = None
        while True:
            query = {"dir": "b", "limit": "512"}
            if token:
                query["from"] = token
            page = self.request("GET", LIST_PATH, query)
            for room_id, roots in (page.get("subscribed") or {}).items():
                for root_id, info in roots.items():
                    result.append((room_id, root_id, bool(info.get("automatic"))))
            token = page.get("end")
            if not token:
                return result

    def thread(self, room_id: str, root_id: str, automatic: bool) -> ThreadFacts:
        quoted = {"room": quote(room_id), "root": quote(root_id)}
        facts = ThreadFacts(room_id, root_id, automatic)
        try:
            facts.events.append(self.request("GET", EVENT_PATH.format(room=quoted["room"], event=quoted["root"])))
            batch: str | None = None
            while True:
                query = {"limit": "100"}
                if batch:
                    query["from"] = batch
                page = self.request("GET", RELATIONS_PATH.format(**quoted), query)
                facts.events.extend(page.get("chunk") or [])
                batch = page.get("next_batch")
                if not batch:
                    break
        except urllib.error.HTTPError as error:
            print(f"  {room_id} {root_id}: read failed ({error.code}); kept", file=sys.stderr)
            facts.events = []
        return facts

    def room_name(self, room_id: str) -> str:
        try:
            return self.request("GET", NAME_PATH.format(room=quote(room_id))).get("name") or room_id
        except urllib.error.HTTPError:
            return room_id

    def unsubscribe(self, room_id: str, root_id: str) -> None:
        self.request("DELETE", SUBSCRIPTION_PATH.format(room=quote(room_id), root=quote(root_id)))


def quote(value: str) -> str:
    return urllib.parse.quote(value, safe="")


def self_test() -> None:
    me = "@me:example.org"
    root = {"type": "m.room.message", "sender": "@a:example.org", "content": {"body": "hi"}}
    reply = {"type": "m.room.message", "sender": "@b:example.org", "content": {"body": "yo"}}
    encrypted = {"type": "m.room.encrypted", "sender": "@b:example.org", "content": {}}
    own = {"type": "m.room.message", "sender": me, "content": {"body": "me too"}}
    mention = {"type": "m.room.message", "sender": "@b:example.org", "content": {"body": "x", "m.mentions": {"user_ids": [me]}}}
    at_room = {"type": "m.room.message", "sender": "@b:example.org", "content": {"body": "@room look"}}

    def verdict(events: list[dict], automatic: bool = True, include_encrypted: bool = False) -> Verdict:
        return judge(ThreadFacts("!r", "$root", automatic, events), me, include_encrypted)

    assert not verdict([root, reply]).keep
    assert verdict([root, reply], automatic=False).keep
    assert verdict([root, own]).keep
    assert verdict([dict(root, sender=me), reply]).keep
    assert verdict([root, mention]).keep
    assert verdict([root, at_room]).keep
    assert verdict([root, encrypted]).keep
    assert not verdict([root, encrypted], include_encrypted=True).keep
    assert verdict([]).keep
    print("self-test passed")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--apply", action="store_true", help="unfollow the candidates (asks first)")
    parser.add_argument("--yes", action="store_true", help="with --apply: do not ask")
    parser.add_argument("--include-encrypted", action="store_true", help="also unfollow threads whose mentions are encrypted")
    parser.add_argument("--self-test", action="store_true", help="run the rule tests and stop")
    args = parser.parse_args()

    if args.self_test:
        self_test()
        return 0

    base_url = os.environ.get("MATRIX_HOMESERVER")
    token = os.environ.get("MATRIX_ACCESS_TOKEN")
    if not base_url or not token:
        print("Set MATRIX_HOMESERVER and MATRIX_ACCESS_TOKEN.", file=sys.stderr)
        return 2

    server = Server(base_url, token)
    user_id = server.whoami()
    subscriptions = server.subscriptions()
    print(f"{user_id}: {len(subscriptions)} subscribed threads, {sum(1 for s in subscriptions if s[2])} automatic")

    candidates: list[ThreadFacts] = []
    kept: dict[str, int] = {}
    names: dict[str, str] = {}
    for room_id, root_id, automatic in subscriptions:
        if not automatic:
            kept["manual subscription"] = kept.get("manual subscription", 0) + 1
            continue
        facts = server.thread(room_id, root_id, automatic)
        verdict = judge(facts, user_id, args.include_encrypted)
        if verdict.keep:
            kept[verdict.reason] = kept.get(verdict.reason, 0) + 1
            continue
        candidates.append(facts)
        if room_id not in names:
            names[room_id] = server.room_name(room_id)

    for reason, count in sorted(kept.items()):
        print(f"  kept {count}: {reason}")
    print(f"Candidates to unfollow: {len(candidates)}")
    for facts in candidates:
        root = facts.events[0]
        preview = str((root.get("content") or {}).get("body", "")).replace("\n", " ")[:60]
        print(f"  {names[facts.room_id]} | {facts.root_id} | {len(facts.events) - 1} replies | {preview}")

    if not args.apply:
        print("Dry run: nothing changed. Run with --apply to unfollow the candidates.")
        return 0
    if not candidates:
        return 0
    if not args.yes:
        answer = input(f"Unfollow {len(candidates)} threads for {user_id}? Type yes: ")
        if answer.strip() != "yes":
            print("Nothing changed.")
            return 1

    failures = 0
    for facts in candidates:
        try:
            server.unsubscribe(facts.room_id, facts.root_id)
        except urllib.error.HTTPError as error:
            failures += 1
            print(f"  {facts.room_id} {facts.root_id}: unfollow failed ({error.code})", file=sys.stderr)
    print(f"Unfollowed {len(candidates) - failures} threads, {failures} failures.")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
