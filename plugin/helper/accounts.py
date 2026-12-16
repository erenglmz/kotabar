"""Accounts: which Claude Code and Codex logins kotabar follows.

An account is one login folder of a provider: Claude Code's `CLAUDE_CONFIG_DIR` (default `~/.claude`)
or Codex's `CODEX_HOME` (default `~/.codex`). kotabar never logs in and never writes to these
folders; it only reads them. Someone with two Claude subscriptions runs Claude Code with two
config folders, and adds both here.

The list lives in `config.json` (state folder) under "accounts":

    {"id": "claude", "provider": "claude", "name": "Claude", "dir": "", "color": "orange", "enabled": true}

- `dir` "" means the provider's default folder (the environment variable, else the default path).
  The default accounts keep the ids "claude" and "codex", so their state files stay where they were.
- `color` is one of Dux's accent slots (ACCENTS); the interface turns it into a theme color.
- Without an "accounts" key every provider's default account is followed, as before accounts existed.
"""
import base64
import glob
import json
import os
import re
import uuid

from common import read_json, state_dir

PROVIDERS = ("claude", "codex")
ACCENTS = ("red", "orange", "yellow", "green", "teal", "blue", "purple", "pink")
DEFAULT_COLOR = {"claude": "orange", "codex": "teal"}
DEFAULT_NAME = {"claude": "Claude", "codex": "Codex"}
LOGIN_FILE = {"claude": ".credentials.json", "codex": "auth.json"}
NAME_MAX = 24


def default_dir(provider):
    if provider == "claude":
        return os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude")
    return os.environ.get("CODEX_HOME") or os.path.expanduser("~/.codex")


def resolve_dir(acc):
    d = acc.get("dir") or ""
    return os.path.realpath(os.path.expanduser(d)) if d else default_dir(acc["provider"])


def is_default(acc):
    return not acc.get("dir")


def default_accounts():
    return [{"id": p, "provider": p, "name": DEFAULT_NAME[p], "dir": "", "color": DEFAULT_COLOR[p],
             "enabled": True} for p in PROVIDERS]


def _clean(acc):
    """A stored entry → a valid account, or None. Unknown fields are dropped, bad values defaulted."""
    if not isinstance(acc, dict) or acc.get("provider") not in PROVIDERS:
        return None
    aid = acc.get("id")
    if not isinstance(aid, str) or not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,40}", aid):
        return None
    p = acc["provider"]
    name = acc.get("name") if isinstance(acc.get("name"), str) and acc["name"].strip() else DEFAULT_NAME[p]
    d = acc.get("dir") if isinstance(acc.get("dir"), str) else ""
    return {"id": aid, "provider": p, "name": name.strip()[:NAME_MAX], "dir": d,
            "color": acc.get("color") if acc.get("color") in ACCENTS else DEFAULT_COLOR[p],
            "enabled": acc.get("enabled") is not False}


def from_config(cfg):
    """config.json content → account list (defaults when there is no list)."""
    raw = cfg.get("accounts") if isinstance(cfg, dict) else None
    if not isinstance(raw, list):
        return default_accounts()
    out, seen = [], set()
    for a in raw:
        a = _clean(a)
        if a and a["id"] not in seen:
            seen.add(a["id"])
            out.append(a)
    return out


def folder_label(folder, provider):
    """`~/.claude-alt` → "alt": the part of the folder name that tells accounts apart."""
    base = os.path.basename(os.path.normpath(folder)).lstrip(".")
    for prefix in (provider + "-", provider + "_", provider):
        if base.startswith(prefix):
            base = base[len(prefix):]
            break
    return base


def free_color(provider, used):
    """The accent of a new account: the provider's default, else the first one no account uses, else
    the least used. Red and yellow come late (they read as warnings), the other provider's default last."""
    order = [DEFAULT_COLOR[provider], "blue", "purple", "green", "pink", "yellow", "red"]
    order += [c for c in ACCENTS if c not in order]
    return min(order, key=used.count)


def unique_name(name, taken):
    """`name`, or `name 2`, `name 3`… if another account already has it (ignoring case)."""
    name = name[:NAME_MAX]
    seen = {t.casefold() for t in taken}
    out, n = name, 1
    while out.casefold() in seen:
        n += 1
        suffix = f" {n}"
        out = name[:NAME_MAX - len(suffix)].rstrip() + suffix
    return out


def new_id(provider, _name, taken):
    # A full UUID also puts new IDs outside the old name-derived format.
    aid = f"{provider}-{uuid.uuid4().hex}"
    while aid in taken:
        aid = f"{provider}-{uuid.uuid4().hex}"
    return aid


class ConfigUnreadable(Exception):
    """config.json exists but cannot be read or is not a JSON object (e.g. half saved by an editor).
    Writers refuse instead of replacing it with only their own field; `code` is the CLI error code."""
    code = "config_unreadable"


_last_good = {}   # config.json path → its last successfully read content (JSON text), this process only


def config_path():
    return os.path.join(state_dir(), "config.json")


def clean_disabled(value):
    if not isinstance(value, (list, tuple, set, frozenset)):
        return set()
    return {name for name in value if isinstance(name, str) and name in PROVIDERS}


def load_config():
    """config.json → dict. A missing file is an empty config; a file that exists but cannot be read
    or parsed raises ConfigUnreadable. For writers: they must never act on a guess."""
    path = config_path()
    try:
        with open(path) as fh:
            cfg = json.load(fh)
    except FileNotFoundError:
        cfg = {}
    except (OSError, ValueError):
        raise ConfigUnreadable() from None
    if not isinstance(cfg, dict):
        raise ConfigUnreadable()
    if "disabled" in cfg:
        cfg["disabled"] = sorted(clean_disabled(cfg["disabled"]))
    _last_good[path] = json.dumps(cfg)
    return cfg


def read_config():
    """For readers: config.json, or while it is unreadable the last good content this process read;
    None when it is unreadable and nothing good was read yet (callers must not delete anything then)."""
    try:
        return load_config()
    except ConfigUnreadable:
        good = _last_good.get(config_path())
        return json.loads(good) if good is not None else None


def configured():
    """The account list from config.json (the same file the helper's `accounts` command writes).
    While config.json is unreadable: the last good list, or the default accounts if none is known."""
    cfg = read_config()
    return from_config(cfg if cfg is not None else {})


def folders(provider, items=None):
    """[(account id, folder)] of the provider's followed accounts. With no account of the provider in
    the list at all, its default folder (agent tracking worked before accounts existed)."""
    items = configured() if items is None else items
    mine = [a for a in items if a["provider"] == provider]
    if not mine:
        return [(provider, default_dir(provider))]
    return [(a["id"], resolve_dir(a)) for a in mine if a["enabled"]]


# ---------------------------------------------------------------- identity (read-only)

def _jwt_claims(token):
    """Payload of a JWT, without verifying it (only to show which account a folder holds)."""
    try:
        part = token.split(".")[1]
        claims = json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))
        return claims if isinstance(claims, dict) else {}
    except (AttributeError, IndexError, ValueError):
        return {}


def identity(provider, folder, default=False):
    """Who is logged in a folder → {"logged_in", "email", "plan", "uid"}. Tokens are never returned."""
    out = {"logged_in": False, "email": None, "plan": None, "uid": None}
    login = read_json(os.path.join(folder, LOGIN_FILE[provider]))
    if not isinstance(login, dict):
        return out
    if provider == "claude":
        oauth = login.get("claudeAiOauth")
        if not isinstance(oauth, dict):
            return out
        out["logged_in"] = True
        out["plan"] = oauth.get("subscriptionType") if isinstance(oauth.get("subscriptionType"), str) else None
        # Claude Code keeps the profile next to the folder for the default (~/.claude.json), inside it otherwise
        prof_path = (os.path.expanduser("~/.claude.json") if default and not os.environ.get("CLAUDE_CONFIG_DIR")
                     else os.path.join(folder, ".claude.json"))
        prof = read_json(prof_path)
        prof = prof.get("oauthAccount") if isinstance(prof, dict) else None
        if isinstance(prof, dict):
            out["email"] = prof.get("emailAddress") if isinstance(prof.get("emailAddress"), str) else None
            out["uid"] = prof.get("accountUuid") if isinstance(prof.get("accountUuid"), str) else None
        return out
    tokens = login.get("tokens")
    if not isinstance(tokens, dict):
        return out
    out["logged_in"] = True
    claims = _jwt_claims(tokens.get("id_token"))
    auth = claims.get("https://api.openai.com/auth")
    out["email"] = claims.get("email") if isinstance(claims.get("email"), str) else None
    if isinstance(auth, dict):
        plan = auth.get("chatgpt_plan_type")
        out["plan"] = plan if isinstance(plan, str) else None
    uid = tokens.get("account_id")
    out["uid"] = uid if isinstance(uid, str) else None
    return out


# ---------------------------------------------------------------- discovery

def candidate_dirs(provider):
    """Folders that may hold a login of the provider: the default and `~/.claude*` / `~/.codex*`."""
    dirs = [default_dir(provider)]
    pattern = os.path.join(os.path.expanduser("~"), ".claude*" if provider == "claude" else ".codex*")
    for d in sorted(glob.glob(pattern)):
        if os.path.isdir(d) and os.path.isfile(os.path.join(d, LOGIN_FILE[provider])):
            dirs.append(d)
    out, seen = [], set()
    for d in dirs:
        r = os.path.realpath(d)
        if r not in seen:
            seen.add(r)
            out.append(r)
    return out


def listing(accounts):
    """Configured accounts with their identity, plus logged-in folders not yet added ("found").
    `duplicate_of` marks an account whose login is the same as an earlier one (counted twice otherwise)."""
    configured, by_uid = [], {}
    used = set()
    for a in accounts:
        folder = resolve_dir(a)
        # Found folders are real paths: a linked default folder (~/.claude → elsewhere) is the same one
        used.add((a["provider"], os.path.realpath(folder)))
        ident = identity(a["provider"], folder, is_default(a))
        key = (a["provider"], ident["uid"]) if ident["uid"] else None
        dup = by_uid.get(key) if key else None
        if key and dup is None:
            by_uid[key] = a["id"]
        configured.append({**a, "path": folder, **ident, "duplicate_of": dup})
    found = []
    for p in PROVIDERS:
        for folder in candidate_dirs(p):
            if (p, folder) in used:
                continue
            ident = identity(p, folder, folder == os.path.realpath(default_dir(p)))
            if ident["logged_in"]:
                found.append({"provider": p, "path": folder, "default": folder == os.path.realpath(default_dir(p)),
                              **ident, "duplicate_of": by_uid.get((p, ident["uid"])) if ident["uid"] else None})
    return {"accounts": configured, "found": found, "colors": list(ACCENTS)}
