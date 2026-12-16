"""The providers kotabar knows, one row each. accounts.py (defaults, identity, folder discovery) and
kotabar.py (collectors, order) read this table.

A collector module offers signature, due, collect, mark_offline, mark_online and view; view() names
the provider with the row's `id` and `name`. The row order is the order shown.
"""
import base64
import json
import os
from dataclasses import dataclass
from types import ModuleType
from typing import Callable

import claude
import codex
from common import read_json


@dataclass(frozen=True)
class Provider:
    id: str
    collector: ModuleType
    name: str               # default account name
    color: str              # default accent (accounts.ACCENTS)
    env_dir: str            # environment variable that moves the default folder
    default_dir: str        # the default folder without it
    dir_glob: str           # names of folders in the home folder that may hold a login
    login_file: str         # in the folder; only ever read
    identity: Callable      # (login dict, folder, default) → identity fields, {} without a login
    deps: Callable          # (folder, account id) → the collector's Deps; None, None: default account
    signature: Callable     # (folder, account id) → signature of the watched local files


def _text(value):
    return value if isinstance(value, str) else None


def _claude_identity(login, folder, default):
    oauth = login.get("claudeAiOauth")
    if not isinstance(oauth, dict):
        return {}
    out = {"logged_in": True, "plan": _text(oauth.get("subscriptionType"))}
    # Claude Code keeps the profile next to the folder for the default (~/.claude.json), inside it otherwise
    prof_path = (os.path.expanduser("~/.claude.json") if default and not os.environ.get("CLAUDE_CONFIG_DIR")
                 else os.path.join(folder, ".claude.json"))
    prof = read_json(prof_path)
    prof = prof.get("oauthAccount") if isinstance(prof, dict) else None
    if isinstance(prof, dict):
        out["email"] = _text(prof.get("emailAddress"))
        out["uid"] = _text(prof.get("accountUuid"))
    return out


def _jwt_claims(token):
    """Payload of a JWT, without verifying it (only to show which account a folder holds)."""
    try:
        part = token.split(".")[1]
        claims = json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))
        return claims if isinstance(claims, dict) else {}
    except (AttributeError, IndexError, ValueError):
        return {}


def _codex_identity(login, folder, default):
    tokens = login.get("tokens")
    if not isinstance(tokens, dict):
        return {}
    claims = _jwt_claims(tokens.get("id_token"))
    auth = claims.get("https://api.openai.com/auth")
    out = {"logged_in": True, "email": _text(claims.get("email")), "uid": _text(tokens.get("account_id"))}
    if isinstance(auth, dict):
        out["plan"] = _text(auth.get("chatgpt_plan_type"))
    return out


REGISTRY = {p.id: p for p in (
    Provider(id="claude", collector=claude, name="Claude", color="orange",
             env_dir="CLAUDE_CONFIG_DIR", default_dir="~/.claude", dir_glob=".claude*",
             login_file=".credentials.json", identity=_claude_identity,
             deps=lambda folder, account_id: claude.Deps.for_account(folder, account_id),
             signature=lambda folder, account_id: claude.signature(folder, account_id)),
    Provider(id="codex", collector=codex, name="Codex", color="teal",
             env_dir="CODEX_HOME", default_dir="~/.codex", dir_glob=".codex*",
             login_file="auth.json", identity=_codex_identity,
             deps=lambda folder, account_id: codex.Deps.for_account(folder),
             signature=lambda folder, account_id: codex.signature(folder)),
)}
