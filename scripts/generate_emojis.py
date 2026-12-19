#!/usr/bin/env python3
"""Generate Sources/EmojiPickerCore/Resources/emojis.json.

Builds the complete official Unicode RGI emoji catalog from
  * https://unicode.org/Public/emoji/latest/emoji-test.txt                  (emoji, groups, names)
  * CLDR English annotations + annotationsDerived (cldr-json)               (names + keywords)
and merges the hand-tuned CURATED slang / popularity table on top.

Usage:
    python3 scripts/generate_emojis.py                  # downloads (cached in scripts/.cache)
    python3 scripts/generate_emojis.py --cache-dir DIR  # use / fill another cache directory
    python3 scripts/generate_emojis.py --offline        # never touch the network (cache must exist)

Output entry shape (all keys but `skinTones` always present):
    {"emoji": "👍", "name": "thumbs up", "keywords": [...], "aliases": [...], "popularity": 100,
     "skinTones": ["👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿"]}
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import urllib.request
from pathlib import Path

EMOJI_TEST_URL = "https://unicode.org/Public/emoji/latest/emoji-test.txt"
CLDR_BASE = "https://raw.githubusercontent.com/unicode-org/cldr-json/main/cldr-json"
ANNOTATIONS_URL = f"{CLDR_BASE}/cldr-annotations-full/annotations/en/annotations.json"
DERIVED_URL = f"{CLDR_BASE}/cldr-annotations-derived-full/annotationsDerived/en/annotations.json"

# Newest Unicode emoji version the target macOS can draw. Verified with CoreText against Apple Color Emoji:
# every single-person emoji up to E17.0 renders as one glyph, E18.0 (🫩 🫹 🫺 …) still falls back to tofu.
MAX_EMOJI_VERSION = 17.0

STOP_WORDS = {
    "with", "and", "of", "the", "on", "in", "to", "for", "a", "an",
    "over", "from", "at", "by", "or", "is", "as", "into",
}

VS16 = "️"
ZWJ = "‍"
SKIN_TONES = [0x1F3FB, 0x1F3FC, 0x1F3FD, 0x1F3FE, 0x1F3FF]  # light -> dark (Fitzpatrick 1-2 … 6)

CURATED: dict[str, dict] = {
    # Faces & emotions
    "😂": {"name": "face with tears of joy", "keywords": ["laugh", "laughing", "funny", "haha", "hilarious", "joy", "tears"], "aliases": ["lmao", "lol", "rofl", "dead"], "popularity": 100},
    "🤣": {"name": "rolling on the floor laughing", "keywords": ["laugh", "laughing", "hilarious", "funny", "haha"], "aliases": ["rofl", "lmao", "lmfao", "lol"], "popularity": 96},
    "😭": {"name": "loudly crying face", "keywords": ["cry", "crying", "sad", "sob", "tears", "upset", "emotional"], "aliases": ["sob", "rip", "mood"], "popularity": 98},
    "😊": {"name": "smiling face with smiling eyes", "keywords": ["smile", "happy", "blush", "warm", "sweet", "glad", "nice"], "aliases": ["happy", "cute", "wholesome"], "popularity": 96},
    "😀": {"name": "grinning face", "keywords": ["happy", "smile", "grin", "cheerful", "glad"], "aliases": ["happy", "yay"], "popularity": 88},
    "😄": {"name": "grinning face with smiling eyes", "keywords": ["happy", "smile", "laugh", "joy", "excited"], "aliases": ["haha", "glad"], "popularity": 90},
    "😁": {"name": "beaming face with smiling eyes", "keywords": ["grin", "happy", "cheese", "excited", "smile"], "aliases": ["cheese", "yay"], "popularity": 86},
    "😅": {"name": "grinning face with sweat", "keywords": ["sweat", "awkward", "nervous", "phew", "relief", "oops"], "aliases": ["phew", "oops", "welp"], "popularity": 94},
    "😉": {"name": "winking face", "keywords": ["wink", "flirt", "playful", "joke", "cheeky"], "aliases": ["wink", "jk"], "popularity": 90},
    "😍": {"name": "smiling face with heart-eyes", "keywords": ["love", "heart", "crush", "adore", "amazing", "gorgeous"], "aliases": ["obsessed", "inlove"], "popularity": 95},
    "🥰": {"name": "smiling face with hearts", "keywords": ["love", "adore", "affection", "sweet", "warm", "cute"], "aliases": ["aww", "wholesome"], "popularity": 93},
    "😘": {"name": "face blowing a kiss", "keywords": ["kiss", "love", "muah", "flirt", "xoxo"], "aliases": ["xoxo", "muah"], "popularity": 89},
    "😎": {"name": "smiling face with sunglasses", "keywords": ["cool", "sunglasses", "awesome", "chill", "smooth", "boss"], "aliases": ["cool", "swag", "chill"], "popularity": 92},
    "🤩": {"name": "star-struck", "keywords": ["amazed", "excited", "star", "wow", "awesome", "impressed"], "aliases": ["wow", "hype"], "popularity": 88},
    "🥳": {"name": "partying face", "keywords": ["party", "celebrate", "birthday", "congrats", "hooray", "woohoo"], "aliases": ["bday", "hbd", "congrats", "woohoo"], "popularity": 92},
    "🤔": {"name": "thinking face", "keywords": ["think", "thinking", "hmm", "wonder", "question", "curious"], "aliases": ["hmm", "idk", "sus"], "popularity": 95},
    "🤨": {"name": "face with raised eyebrow", "keywords": ["skeptical", "doubt", "suspicious", "really", "bruh"], "aliases": ["sus", "bruh", "really"], "popularity": 86},
    "😐": {"name": "neutral face", "keywords": ["neutral", "meh", "blank", "deadpan", "ok"], "aliases": ["meh", "bruh"], "popularity": 82},
    "🙄": {"name": "face with rolling eyes", "keywords": ["eyeroll", "annoyed", "whatever", "sigh", "sarcasm"], "aliases": ["smh", "ugh", "whatever"], "popularity": 90},
    "😬": {"name": "grimacing face", "keywords": ["awkward", "yikes", "oops", "cringe", "nervous", "eek"], "aliases": ["yikes", "cringe", "oops"], "popularity": 91},
    "😌": {"name": "relieved face", "keywords": ["relieved", "calm", "peaceful", "phew", "relaxed"], "aliases": ["phew", "zen"], "popularity": 84},
    "😴": {"name": "sleeping face", "keywords": ["sleep", "sleeping", "tired", "nap", "bed", "goodnight", "bored"], "aliases": ["zzz", "gn", "tired", "nap"], "popularity": 88},
    "🥱": {"name": "yawning face", "keywords": ["yawn", "tired", "sleepy", "bored", "exhausted"], "aliases": ["tired", "sleepy"], "popularity": 82},
    "🤯": {"name": "exploding head", "keywords": ["mindblown", "mind blown", "shocked", "amazed", "whoa", "insane", "crazy"], "aliases": ["mindblown", "mind blown", "omg", "whoa", "wtf"], "popularity": 91},
    "😱": {"name": "face screaming in fear", "keywords": ["scream", "shock", "scared", "omg", "horror", "no"], "aliases": ["omg", "wtf", "yikes"], "popularity": 89},
    "😳": {"name": "flushed face", "keywords": ["flushed", "embarrassed", "shy", "whoa", "surprised"], "aliases": ["oops", "whoa", "shy"], "popularity": 88},
    "🥺": {"name": "pleading face", "keywords": ["please", "puppy", "cute", "beg", "aww", "sorry"], "aliases": ["pls", "plz", "aww", "sorry"], "popularity": 93},
    "😢": {"name": "crying face", "keywords": ["sad", "cry", "tear", "sorry", "hurt"], "aliases": ["sad", "aww"], "popularity": 88},
    "😔": {"name": "pensive face", "keywords": ["sad", "sorry", "disappointed", "down", "sigh"], "aliases": ["sad", "sorry"], "popularity": 84},
    "😤": {"name": "face with steam from nose", "keywords": ["angry", "frustrated", "proud", "determined", "huff"], "aliases": ["mad", "grr"], "popularity": 83},
    "😡": {"name": "pouting face", "keywords": ["angry", "mad", "furious", "rage", "upset"], "aliases": ["mad", "angry", "rage"], "popularity": 87},
    "🤬": {"name": "face with symbols on mouth", "keywords": ["swear", "cursing", "angry", "furious", "rage"], "aliases": ["wtf", "furious"], "popularity": 82},
    "🤢": {"name": "nauseated face", "keywords": ["sick", "gross", "disgusting", "yuck", "ew"], "aliases": ["ew", "yuck", "gross", "sick"], "popularity": 80},
    "🤒": {"name": "face with thermometer", "keywords": ["sick", "ill", "fever", "flu", "unwell"], "aliases": ["sick", "ill"], "popularity": 78},
    "🤓": {"name": "nerd face", "keywords": ["nerd", "geek", "smart", "glasses", "study", "actually"], "aliases": ["nerd", "geek"], "popularity": 84},
    "🫠": {"name": "melting face", "keywords": ["melting", "awkward", "hot", "overwhelmed", "done", "help"], "aliases": ["melt", "mood"], "popularity": 89},
    "🫡": {"name": "saluting face", "keywords": ["salute", "respect", "yes", "roger", "copy", "aye", "understood"], "aliases": ["salute", "o7", "roger", "boss"], "popularity": 91},
    "🫣": {"name": "face with peeking eye", "keywords": ["peek", "shy", "nervous", "scared", "curious"], "aliases": ["peek", "oops"], "popularity": 86},
    "🤫": {"name": "shushing face", "keywords": ["shh", "quiet", "secret", "hush", "silent"], "aliases": ["shh", "secret"], "popularity": 82},
    "🤗": {"name": "smiling face with open hands", "keywords": ["hug", "warm", "welcome", "care", "friendly"], "aliases": ["hug", "hugs"], "popularity": 86},
    "😏": {"name": "smirking face", "keywords": ["smirk", "sly", "cheeky", "flirt", "smooth"], "aliases": ["smirk", "hehe"], "popularity": 85},
    "😇": {"name": "smiling face with halo", "keywords": ["angel", "innocent", "blessed", "good", "halo"], "aliases": ["angel", "innocent"], "popularity": 83},
    "🤡": {"name": "clown face", "keywords": ["clown", "fool", "silly", "joke", "dumb"], "aliases": ["clown", "fool"], "popularity": 85},
    "💀": {"name": "skull", "keywords": ["dead", "skull", "death", "hilarious", "dying", "spooky"], "aliases": ["dead", "rip", "lmao", "ded"], "popularity": 97},
    "👻": {"name": "ghost", "keywords": ["ghost", "spooky", "halloween", "boo", "haunt", "vanish"], "aliases": ["boo", "ghost"], "popularity": 85},
    "💩": {"name": "pile of poo", "keywords": ["poop", "crap", "shit", "bad", "stink"], "aliases": ["poop", "poo", "crap"], "popularity": 84},
    "🤖": {"name": "robot", "keywords": ["robot", "ai", "bot", "tech", "automation", "machine"], "aliases": ["bot", "ai"], "popularity": 86},
    "👽": {"name": "alien", "keywords": ["alien", "ufo", "space", "weird", "extraterrestrial"], "aliases": ["alien", "ufo"], "popularity": 78},

    # Hands & gestures
    "👍": {"name": "thumbs up", "keywords": ["thumbs", "yes", "ok", "good", "great", "nice", "agree", "approve", "cool", "done"], "aliases": ["ok", "okay", "yes", "yep", "lgtm", "nice", "good", "gg"], "popularity": 100},
    "👎": {"name": "thumbs down", "keywords": ["no", "bad", "dislike", "nope", "disagree", "boo"], "aliases": ["no", "nope", "bad"], "popularity": 86},
    "👏": {"name": "clapping hands", "keywords": ["clap", "applause", "bravo", "congrats", "well", "great"], "aliases": ["bravo", "congrats", "gg"], "popularity": 94},
    "🙌": {"name": "raising hands", "keywords": ["hooray", "yay", "celebrate", "praise", "awesome", "woohoo", "thanks"], "aliases": ["yay", "woohoo", "hype"], "popularity": 93},
    "🙏": {"name": "folded hands", "keywords": ["please", "thanks", "thank", "pray", "grateful", "appreciate", "hope", "namaste"], "aliases": ["thx", "ty", "pls", "plz", "thanks", "pray"], "popularity": 98},
    "🤝": {"name": "handshake", "keywords": ["deal", "agree", "partner", "welcome", "handshake", "team", "thanks"], "aliases": ["deal", "agreed", "gg"], "popularity": 90},
    "👋": {"name": "waving hand", "keywords": ["wave", "hello", "hi", "hey", "bye", "goodbye", "welcome"], "aliases": ["hi", "hey", "hello", "bye", "cya"], "popularity": 94},
    "✌️": {"name": "victory hand", "keywords": ["peace", "victory", "bye", "chill", "two"], "aliases": ["peace", "bye", "gg"], "popularity": 88},
    "🤞": {"name": "crossed fingers", "keywords": ["luck", "hope", "fingers", "wish", "hopefully"], "aliases": ["luck", "hope", "gl"], "popularity": 88},
    "👌": {"name": "ok hand", "keywords": ["ok", "perfect", "nice", "good", "gotcha", "fine"], "aliases": ["ok", "okay", "perfect", "chefskiss"], "popularity": 90},
    "🤌": {"name": "pinched fingers", "keywords": ["italian", "chef", "perfect", "kiss", "what"], "aliases": ["chefskiss", "perfect"], "popularity": 85},
    "💪": {"name": "flexed biceps", "keywords": ["strong", "muscle", "flex", "gym", "workout", "power", "yougotthis"], "aliases": ["flex", "strong", "gym", "gains"], "popularity": 92},
    "🫶": {"name": "heart hands", "keywords": ["love", "heart", "thanks", "appreciate", "support"], "aliases": ["love", "thx", "ty"], "popularity": 92},
    "👀": {"name": "eyes", "keywords": ["eyes", "look", "looking", "watch", "see", "curious", "interesting", "check"], "aliases": ["look", "peek", "sus", "interesting"], "popularity": 96},
    "🧠": {"name": "brain", "keywords": ["brain", "smart", "think", "genius", "idea", "mind", "iq"], "aliases": ["smart", "genius", "bigbrain"], "popularity": 86},
    "🤷": {"name": "person shrugging", "keywords": ["shrug", "idk", "dunno", "whatever", "maybe"], "aliases": ["idk", "shrug", "dunno"], "popularity": 90},
    "🤦": {"name": "person facepalming", "keywords": ["facepalm", "smh", "doh", "oops", "ugh"], "aliases": ["smh", "facepalm", "doh"], "popularity": 88},
    "👇": {"name": "backhand index pointing down", "keywords": ["down", "below", "under", "here"], "aliases": ["below", "down"], "popularity": 84},
    "👆": {"name": "backhand index pointing up", "keywords": ["up", "above", "this", "agree"], "aliases": ["above", "this", "up"], "popularity": 84},
    "👉": {"name": "backhand index pointing right", "keywords": ["right", "next", "point", "arrow", "here"], "aliases": ["next", "right"], "popularity": 84},
    "👈": {"name": "backhand index pointing left", "keywords": ["left", "back", "point"], "aliases": ["left", "back"], "popularity": 80},

    # Hearts & love
    "❤️": {"name": "red heart", "keywords": ["heart", "love", "like", "romance", "care", "favorite"], "aliases": ["love", "heart", "ily", "luv"], "popularity": 100},
    "🧡": {"name": "orange heart", "keywords": ["heart", "love", "orange", "warm"], "aliases": ["orangeheart"], "popularity": 76},
    "💛": {"name": "yellow heart", "keywords": ["heart", "love", "yellow", "friendship"], "aliases": ["yellowheart"], "popularity": 78},
    "💚": {"name": "green heart", "keywords": ["heart", "love", "green", "eco"], "aliases": ["greenheart"], "popularity": 78},
    "💙": {"name": "blue heart", "keywords": ["heart", "love", "blue", "trust"], "aliases": ["blueheart"], "popularity": 80},
    "💜": {"name": "purple heart", "keywords": ["heart", "love", "purple"], "aliases": ["purpleheart"], "popularity": 82},
    "🖤": {"name": "black heart", "keywords": ["heart", "love", "black", "dark"], "aliases": ["blackheart"], "popularity": 80},
    "🤍": {"name": "white heart", "keywords": ["heart", "love", "white", "pure"], "aliases": ["whiteheart"], "popularity": 80},
    "💔": {"name": "broken heart", "keywords": ["heartbreak", "sad", "broken", "hurt", "breakup"], "aliases": ["heartbreak", "rip", "ouch"], "popularity": 88},
    "❤️‍🔥": {"name": "heart on fire", "keywords": ["passion", "love", "fire", "heart", "burning", "fire heart", "burning heart"], "aliases": ["passion", "hot", "fire heart", "burning heart", "heart on fire"], "popularity": 86},
    "💕": {"name": "two hearts", "keywords": ["love", "hearts", "cute", "romance"], "aliases": ["love", "cute"], "popularity": 84},
    "💖": {"name": "sparkling heart", "keywords": ["love", "heart", "sparkle", "cute"], "aliases": ["love"], "popularity": 82},
    "💯": {"name": "hundred points", "keywords": ["100", "hundred", "perfect", "agree", "facts", "true", "real"], "aliases": ["100", "facts", "fax", "true", "fr"], "popularity": 95},

    # Symbols, status & productivity
    "🔥": {"name": "fire", "keywords": ["fire", "flame", "hot", "burn", "awesome", "spicy", "amazing", "sick"], "aliases": ["lit", "heat", "banger", "goated"], "popularity": 100},
    "✨": {"name": "sparkles", "keywords": ["sparkle", "sparkles", "magic", "shine", "clean", "new", "pretty", "vibe", "fancy"], "aliases": ["magic", "vibe", "shiny", "clean"], "popularity": 98},
    "🎉": {"name": "party popper", "keywords": ["party", "celebrate", "congrats", "congratulations", "tada", "confetti", "birthday", "launch", "win"], "aliases": ["congrats", "gratz", "tada", "hbd", "bday", "woohoo"], "popularity": 98},
    "🎊": {"name": "confetti ball", "keywords": ["confetti", "party", "celebrate", "congrats"], "aliases": ["congrats", "party"], "popularity": 82},
    "🎈": {"name": "balloon", "keywords": ["balloon", "birthday", "party", "celebrate"], "aliases": ["bday", "hbd"], "popularity": 82},
    "🎁": {"name": "wrapped gift", "keywords": ["gift", "present", "birthday", "surprise", "christmas"], "aliases": ["gift", "present"], "popularity": 86},
    "🚀": {"name": "rocket", "keywords": ["rocket", "launch", "ship", "deploy", "fast", "space", "moon", "growth", "startup"], "aliases": ["ship", "shipit", "deploy", "launch", "lfg"], "popularity": 97},
    "✅": {"name": "check mark button", "keywords": ["check", "check mark", "done", "yes", "complete", "approved", "verified", "ok", "fixed", "pass"], "aliases": ["done", "ok", "yes", "lgtm", "pass", "fixed"], "popularity": 97},
    "❌": {"name": "cross mark", "keywords": ["no", "cross", "wrong", "error", "fail", "cancel", "delete", "remove", "nope"], "aliases": ["no", "nope", "fail", "wrong", "x"], "popularity": 94},
    "⚠️": {"name": "warning", "keywords": ["warning", "alert", "caution", "danger", "careful", "attention"], "aliases": ["warn", "alert", "careful"], "popularity": 91},
    "🚨": {"name": "police car light", "keywords": ["alert", "emergency", "urgent", "siren", "alarm", "breaking"], "aliases": ["urgent", "alert", "sos", "psa"], "popularity": 88},
    "🛑": {"name": "stop sign", "keywords": ["stop", "halt", "wait", "blocked", "blocker"], "aliases": ["stop", "hold", "blocker"], "popularity": 84},
    "❓": {"name": "red question mark", "keywords": ["question", "what", "why", "help", "confused", "ask"], "aliases": ["what", "wtf", "huh"], "popularity": 82},
    "❗️": {"name": "red exclamation mark", "keywords": ["important", "urgent", "wow", "alert", "bang"], "aliases": ["important", "urgent"], "popularity": 82},
    "💡": {"name": "light bulb", "keywords": ["idea", "bulb", "tip", "smart", "eureka", "hint", "think"], "aliases": ["idea", "tip", "eureka"], "popularity": 93},
    "⚡": {"name": "high voltage", "keywords": ["lightning", "zap", "fast", "power", "energy", "electric", "bolt", "speed"], "aliases": ["zap", "fast", "bolt", "speed"], "popularity": 92},
    "⭐": {"name": "star", "keywords": ["star", "favorite", "best", "rate", "gold", "awesome"], "aliases": ["star", "fav", "top"], "popularity": 91},
    "🌟": {"name": "glowing star", "keywords": ["star", "shine", "awesome", "amazing", "glow"], "aliases": ["star", "shine"], "popularity": 86},
    "🎯": {"name": "bullseye", "keywords": ["target", "goal", "bullseye", "exact", "spot", "accurate", "focus", "nail"], "aliases": ["target", "goal", "bingo", "spoton"], "popularity": 92},
    "🏆": {"name": "trophy", "keywords": ["trophy", "win", "winner", "champion", "award", "first", "best"], "aliases": ["win", "champ", "gg", "goat"], "popularity": 90},
    "🥇": {"name": "1st place medal", "keywords": ["first", "gold", "medal", "winner", "number1", "best"], "aliases": ["first", "gold", "win"], "popularity": 84},
    "👑": {"name": "crown", "keywords": ["crown", "king", "queen", "boss", "royal", "best", "legend"], "aliases": ["king", "queen", "boss", "goat"], "popularity": 90},
    "💎": {"name": "gem stone", "keywords": ["gem", "diamond", "jewel", "valuable", "rare", "precious", "rich"], "aliases": ["gem", "diamond", "rare"], "popularity": 86},
    "💰": {"name": "money bag", "keywords": ["money", "cash", "rich", "salary", "pay", "price", "dollar", "profit", "budget"], "aliases": ["money", "cash", "rich", "pay"], "popularity": 92},
    "💸": {"name": "money with wings", "keywords": ["money", "spend", "expensive", "cost", "broke", "pay"], "aliases": ["expensive", "broke", "spend"], "popularity": 89},
    "📈": {"name": "chart increasing", "keywords": ["chart", "growth", "up", "profit", "metrics", "analytics", "trend", "stonks"], "aliases": ["stonks", "growth", "up"], "popularity": 88},
    "📉": {"name": "chart decreasing", "keywords": ["chart", "down", "drop", "loss", "crash"], "aliases": ["down", "drop"], "popularity": 80},
    "📌": {"name": "pushpin", "keywords": ["pin", "note", "bookmark", "remember", "important", "location"], "aliases": ["pin", "todo"], "popularity": 86},
    "📎": {"name": "paperclip", "keywords": ["attach", "attachment", "paperclip", "file"], "aliases": ["attach"], "popularity": 78},
    "🔗": {"name": "link", "keywords": ["link", "url", "chain", "connect", "web"], "aliases": ["link", "url"], "popularity": 84},
    "🔒": {"name": "locked", "keywords": ["lock", "locked", "private", "secure", "security", "password", "secret"], "aliases": ["lock", "secure", "private"], "popularity": 86},
    "🔑": {"name": "key", "keywords": ["key", "password", "unlock", "secret", "access", "important"], "aliases": ["key", "access"], "popularity": 86},
    "🔔": {"name": "bell", "keywords": ["bell", "notify", "notification", "reminder", "ping", "alert"], "aliases": ["ping", "remind"], "popularity": 84},
    "⏰": {"name": "alarm clock", "keywords": ["time", "clock", "alarm", "deadline", "late", "morning", "wake", "reminder"], "aliases": ["time", "deadline", "late", "urgent"], "popularity": 88},
    "⏳": {"name": "hourglass not done", "keywords": ["wait", "waiting", "loading", "time", "soon", "pending", "patience"], "aliases": ["wait", "pending", "loading", "soon"], "popularity": 87},
    "📅": {"name": "calendar", "keywords": ["calendar", "date", "schedule", "meeting", "event", "plan"], "aliases": ["date", "meeting", "schedule"], "popularity": 85},
    "📝": {"name": "memo", "keywords": ["note", "notes", "write", "memo", "todo", "list", "doc", "draft"], "aliases": ["note", "todo", "doc", "write"], "popularity": 89},
    "📚": {"name": "books", "keywords": ["book", "books", "read", "study", "learn", "docs", "library"], "aliases": ["docs", "study", "read"], "popularity": 84},
    "🔍": {"name": "magnifying glass tilted left", "keywords": ["search", "find", "look", "investigate", "inspect", "zoom", "debug"], "aliases": ["search", "find", "inspect"], "popularity": 88},
    "🔧": {"name": "wrench", "keywords": ["fix", "wrench", "tool", "repair", "config", "settings", "build"], "aliases": ["fix", "tool", "repair"], "popularity": 85},
    "🛠️": {"name": "hammer and wrench", "keywords": ["build", "tools", "fix", "work", "dev", "maintenance", "craft"], "aliases": ["build", "wip", "fix"], "popularity": 87},
    "⚙️": {"name": "gear", "keywords": ["settings", "gear", "config", "system", "preferences", "engine"], "aliases": ["settings", "config"], "popularity": 84},
    "💻": {"name": "laptop", "keywords": ["laptop", "code", "coding", "computer", "work", "dev", "mac", "tech", "wfh"], "aliases": ["code", "dev", "work", "wfh", "mac"], "popularity": 91},
    "📱": {"name": "mobile phone", "keywords": ["phone", "mobile", "iphone", "app", "call", "text"], "aliases": ["phone", "iphone", "mobile"], "popularity": 86},
    "📧": {"name": "e-mail", "keywords": ["email", "mail", "message", "inbox", "send"], "aliases": ["email", "mail"], "popularity": 82},
    "🗑️": {"name": "wastebasket", "keywords": ["trash", "delete", "garbage", "bin", "junk", "remove"], "aliases": ["trash", "delete"], "popularity": 82},
    "🚩": {"name": "triangular flag", "keywords": ["flag", "redflag", "red flag", "warning", "issue", "report"], "aliases": ["redflag", "red flag", "flag"], "popularity": 86},
    "🏁": {"name": "chequered flag", "keywords": ["finish", "done", "race", "complete", "goal"], "aliases": ["finish", "done"], "popularity": 80},
    "🐛": {"name": "bug", "keywords": ["bug", "error", "issue", "glitch", "insect", "debug", "fix"], "aliases": ["bug", "glitch", "debug"], "popularity": 90},
    "🧪": {"name": "test tube", "keywords": ["test", "testing", "experiment", "science", "lab", "beta"], "aliases": ["test", "experiment", "beta"], "popularity": 84},
    "📦": {"name": "package", "keywords": ["package", "box", "ship", "delivery", "release", "bundle", "build"], "aliases": ["ship", "release", "pkg"], "popularity": 85},
    "🧹": {"name": "broom", "keywords": ["clean", "cleanup", "sweep", "refactor", "tidy"], "aliases": ["clean", "cleanup"], "popularity": 82},
    "📸": {"name": "camera with flash", "keywords": ["camera", "photo", "picture", "pic", "snap", "screenshot"], "aliases": ["photo", "pic", "snap"], "popularity": 85},
    "🎬": {"name": "clapper board", "keywords": ["movie", "video", "film", "action", "cinema", "record"], "aliases": ["movie", "video", "film"], "popularity": 83},
    "🎵": {"name": "musical note", "keywords": ["music", "song", "note", "audio", "tune", "vibe"], "aliases": ["music", "song", "tune"], "popularity": 88},
    "🎧": {"name": "headphone", "keywords": ["headphones", "music", "listen", "podcast", "audio", "focus"], "aliases": ["music", "podcast", "focus"], "popularity": 86},
    "🎮": {"name": "video game", "keywords": ["game", "gaming", "play", "controller", "gg", "fun"], "aliases": ["game", "gaming", "gg"], "popularity": 88},
    "🎲": {"name": "game die", "keywords": ["dice", "random", "luck", "chance", "bet", "roll"], "aliases": ["random", "bet"], "popularity": 78},

    # Food & drink
    "☕": {"name": "hot beverage", "keywords": ["coffee", "cafe", "espresso", "latte", "tea", "morning", "caffeine", "break", "drink"], "aliases": ["coffee", "cafe", "café", "tea", "brb"], "popularity": 96},
    "🍕": {"name": "pizza", "keywords": ["pizza", "slice", "food", "cheese", "dinner", "lunch", "hungry", "italian"], "aliases": ["pizza", "slice", "food"], "popularity": 96},
    "🍔": {"name": "hamburger", "keywords": ["burger", "hamburger", "food", "lunch", "dinner", "hungry"], "aliases": ["burger", "lunch"], "popularity": 90},
    "🌮": {"name": "taco", "keywords": ["taco", "mexican", "food", "tuesday", "dinner"], "aliases": ["taco"], "popularity": 86},
    "🍣": {"name": "sushi", "keywords": ["sushi", "japanese", "food", "fish", "dinner"], "aliases": ["sushi"], "popularity": 86},
    "🍜": {"name": "steaming bowl", "keywords": ["ramen", "noodles", "soup", "food", "lunch", "dinner"], "aliases": ["ramen", "noodles", "soup"], "popularity": 85},
    "🍟": {"name": "french fries", "keywords": ["fries", "chips", "food", "snack", "fastfood"], "aliases": ["fries"], "popularity": 84},
    "🍰": {"name": "shortcake", "keywords": ["cake", "dessert", "sweet", "birthday", "treat"], "aliases": ["cake", "dessert"], "popularity": 86},
    "🎂": {"name": "birthday cake", "keywords": ["birthday", "cake", "party", "celebrate", "candles"], "aliases": ["bday", "hbd", "birthday"], "popularity": 92},
    "🍪": {"name": "cookie", "keywords": ["cookie", "snack", "sweet", "bake", "treat"], "aliases": ["cookie", "snack"], "popularity": 83},
    "🍩": {"name": "doughnut", "keywords": ["donut", "doughnut", "sweet", "breakfast", "treat"], "aliases": ["donut"], "popularity": 82},
    "🍦": {"name": "soft ice cream", "keywords": ["icecream", "ice cream", "dessert", "sweet", "summer", "treat"], "aliases": ["icecream", "ice cream"], "popularity": 82},
    "🍺": {"name": "beer mug", "keywords": ["beer", "drink", "cheers", "pub", "bar", "friday"], "aliases": ["beer", "cheers", "drinks"], "popularity": 90},
    "🍻": {"name": "clinking beer mugs", "keywords": ["cheers", "beer", "drinks", "party", "friday", "celebrate"], "aliases": ["cheers", "drinks"], "popularity": 89},
    "🍷": {"name": "wine glass", "keywords": ["wine", "drink", "cheers", "dinner", "classy"], "aliases": ["wine", "cheers"], "popularity": 86},
    "🥂": {"name": "clinking glasses", "keywords": ["cheers", "champagne", "toast", "celebrate", "congrats", "party"], "aliases": ["cheers", "toast", "congrats"], "popularity": 90},
    "🍵": {"name": "teacup without handle", "keywords": ["tea", "matcha", "green", "drink", "calm", "sip"], "aliases": ["tea", "matcha"], "popularity": 84},
    "🍿": {"name": "popcorn", "keywords": ["popcorn", "movie", "drama", "watch", "snack"], "aliases": ["drama", "movie"], "popularity": 88},
    "🍎": {"name": "red apple", "keywords": ["apple", "fruit", "healthy", "food"], "aliases": ["apple"], "popularity": 82},
    "🥑": {"name": "avocado", "keywords": ["avocado", "guac", "healthy", "food", "brunch"], "aliases": ["avocado", "guac"], "popularity": 82},
    "🌶️": {"name": "hot pepper", "keywords": ["spicy", "hot", "chili", "pepper", "drama"], "aliases": ["spicy", "hot"], "popularity": 85},

    # Animals & nature
    "🐶": {"name": "dog face", "keywords": ["dog", "puppy", "pet", "cute", "woof", "pup"], "aliases": ["dog", "puppy", "doggo"], "popularity": 92},
    "🐱": {"name": "cat face", "keywords": ["cat", "kitty", "kitten", "pet", "meow", "cute"], "aliases": ["cat", "kitty"], "popularity": 92},
    "🐐": {"name": "goat", "keywords": ["goat", "greatest", "legend", "best", "animal"], "aliases": ["goat", "goated", "legend"], "popularity": 90},
    "🦊": {"name": "fox", "keywords": ["fox", "clever", "cute", "animal"], "aliases": ["fox"], "popularity": 82},
    "🐻": {"name": "bear", "keywords": ["bear", "cute", "teddy", "animal"], "aliases": ["bear"], "popularity": 82},
    "🐼": {"name": "panda", "keywords": ["panda", "cute", "bear", "animal"], "aliases": ["panda"], "popularity": 82},
    "🐸": {"name": "frog", "keywords": ["frog", "toad", "pepe", "green", "ribbit"], "aliases": ["frog"], "popularity": 84},
    "🦆": {"name": "duck", "keywords": ["duck", "quack", "bird", "debug"], "aliases": ["duck"], "popularity": 82},
    "🦄": {"name": "unicorn", "keywords": ["unicorn", "magic", "rare", "startup", "fantasy"], "aliases": ["unicorn", "magic"], "popularity": 84},
    "🐉": {"name": "dragon", "keywords": ["dragon", "fire", "myth", "epic"], "aliases": ["dragon"], "popularity": 80},
    "🐝": {"name": "honeybee", "keywords": ["bee", "busy", "honey", "buzz", "insect"], "aliases": ["bee", "busy"], "popularity": 80},
    "🦋": {"name": "butterfly", "keywords": ["butterfly", "pretty", "nature", "change"], "aliases": ["butterfly"], "popularity": 82},
    "🐍": {"name": "snake", "keywords": ["snake", "python", "sneaky", "code"], "aliases": ["python", "snake"], "popularity": 83},
    "🐙": {"name": "octopus", "keywords": ["octopus", "github", "sea", "tentacles"], "aliases": ["octopus"], "popularity": 78},
    "🦀": {"name": "crab", "keywords": ["crab", "rust", "beach", "sea"], "aliases": ["rust", "crab"], "popularity": 80},
    "☀️": {"name": "sun", "keywords": ["sun", "sunny", "morning", "warm", "bright", "summer", "weather", "good"], "aliases": ["sun", "gm", "morning", "summer"], "popularity": 92},
    "🌙": {"name": "crescent moon", "keywords": ["moon", "night", "sleep", "goodnight", "dark", "evening"], "aliases": ["moon", "night", "gn"], "popularity": 88},
    "🌧️": {"name": "cloud with rain", "keywords": ["rain", "rainy", "weather", "wet", "storm", "sad"], "aliases": ["rain"], "popularity": 84},
    "❄️": {"name": "snowflake", "keywords": ["snow", "cold", "winter", "freeze", "ice", "chill"], "aliases": ["snow", "cold", "freeze", "chill"], "popularity": 86},
    "🌈": {"name": "rainbow", "keywords": ["rainbow", "pride", "colorful", "hope", "happy"], "aliases": ["rainbow", "pride"], "popularity": 86},
    "🌊": {"name": "water wave", "keywords": ["wave", "ocean", "beach", "sea", "surf", "water", "vibe"], "aliases": ["ocean", "beach", "surf"], "popularity": 86},
    "🌸": {"name": "cherry blossom", "keywords": ["flower", "blossom", "spring", "pink", "pretty", "sakura"], "aliases": ["flower", "spring", "sakura"], "popularity": 86},
    "🌹": {"name": "rose", "keywords": ["rose", "flower", "love", "romance", "red"], "aliases": ["rose", "flower"], "popularity": 84},
    "🌱": {"name": "seedling", "keywords": ["plant", "grow", "growth", "new", "fresh", "spring", "green", "sprout"], "aliases": ["grow", "plant", "fresh"], "popularity": 84},
    "🌲": {"name": "evergreen tree", "keywords": ["tree", "forest", "nature", "pine", "green", "outdoors"], "aliases": ["tree", "nature"], "popularity": 80},
    "🌍": {"name": "globe showing europe-africa", "keywords": ["earth", "world", "globe", "global", "planet", "international"], "aliases": ["world", "earth", "global"], "popularity": 88},

    # Travel & places
    "✈️": {"name": "airplane", "keywords": ["plane", "flight", "travel", "trip", "vacation", "fly", "airport"], "aliases": ["flight", "travel", "trip", "ooo"], "popularity": 90},
    "🚗": {"name": "automobile", "keywords": ["car", "drive", "driving", "road", "commute", "auto"], "aliases": ["car", "drive", "omw"], "popularity": 86},
    "🚆": {"name": "train", "keywords": ["train", "rail", "commute", "transit", "travel"], "aliases": ["train"], "popularity": 78},
    "🚲": {"name": "bicycle", "keywords": ["bike", "bicycle", "cycling", "ride"], "aliases": ["bike"], "popularity": 78},
    "🏠": {"name": "house", "keywords": ["home", "house", "wfh", "remote", "stay", "building"], "aliases": ["home", "wfh", "house"], "popularity": 88},
    "🏖️": {"name": "beach with umbrella", "keywords": ["beach", "vacation", "holiday", "summer", "relax", "ooo"], "aliases": ["vacation", "pto", "ooo", "beach"], "popularity": 88},
    "🏃": {"name": "person running", "keywords": ["run", "running", "fast", "hurry", "rush", "omw", "sprint", "exercise"], "aliases": ["omw", "run", "sprint", "brb"], "popularity": 87},
    # Colour hearts & 2-word phrases (typing "green heart" must land on 💚, not "green" + a generic heart)
    "🩷": {"name": "pink heart", "keywords": ["heart", "love", "pink", "cute", "sweet"], "aliases": ["pinkheart"], "popularity": 76},
    "🩵": {"name": "light blue heart", "keywords": ["heart", "love", "blue", "light blue", "sky", "cyan"], "aliases": ["lightblueheart", "light blue heart"], "popularity": 70},
    "🩶": {"name": "grey heart", "keywords": ["heart", "love", "grey", "gray", "silver", "neutral"], "aliases": ["greyheart", "gray heart", "grayheart"], "popularity": 70},
    "🤎": {"name": "brown heart", "keywords": ["heart", "love", "brown", "earth", "coffee"], "aliases": ["brownheart"], "popularity": 74},
    "🌭": {"name": "hot dog", "keywords": ["hotdog", "hot dog", "sausage", "food", "frankfurter", "snack"], "aliases": ["hotdog", "hot dog"], "popularity": 80},
    "🍨": {"name": "ice cream", "keywords": ["icecream", "ice cream", "dessert", "sweet", "cold", "treat"], "aliases": ["icecream"], "popularity": 74},
    "🐈‍⬛": {"name": "black cat", "keywords": ["cat", "black", "halloween", "lucky", "spooky"], "aliases": ["blackcat"], "popularity": 72},
    "🐻‍❄️": {"name": "polar bear", "keywords": ["bear", "polar", "arctic", "snow", "cold"], "aliases": ["polarbear"], "popularity": 70},
    "🟢": {"name": "green circle", "keywords": ["circle", "green", "dot", "ok", "online", "go"], "aliases": ["greencircle"], "popularity": 78},
    "🔴": {"name": "red circle", "keywords": ["circle", "red", "dot", "record", "live", "stop"], "aliases": ["redcircle"], "popularity": 78},
    "🔵": {"name": "blue circle", "keywords": ["circle", "blue", "dot"], "aliases": ["bluecircle"], "popularity": 74},
    "🟡": {"name": "yellow circle", "keywords": ["circle", "yellow", "dot", "caution", "warning"], "aliases": ["yellowcircle"], "popularity": 72},
    "🟣": {"name": "purple circle", "keywords": ["circle", "purple", "dot"], "aliases": ["purplecircle"], "popularity": 70},
    "🟠": {"name": "orange circle", "keywords": ["circle", "orange", "dot"], "aliases": ["orangecircle"], "popularity": 70},
    "⚫": {"name": "black circle", "keywords": ["circle", "black", "dot"], "aliases": ["blackcircle"], "popularity": 70},
    "⚪": {"name": "white circle", "keywords": ["circle", "white", "dot"], "aliases": ["whitecircle"], "popularity": 70},
}


# ---------------------------------------------------------------------------------------------------------------------
# Enrichment tables
# ---------------------------------------------------------------------------------------------------------------------

# Extra search words for flags, keyed by 2-letter ISO code (derived from the two regional indicators).
FLAG_ALIASES: dict[str, list[str]] = {
    "us": ["usa", "america", "united states of america"],
    "gb": ["uk", "britain", "great britain", "england", "united kingdom"],
    "ae": ["uae", "emirates"],
    "eu": ["europe", "european union"],
    "un": ["united nations"],
    "de": ["deutschland"],
    "pl": ["polska"],
    "es": ["espana"],
    "br": ["brasil"],
    "tr": ["turkey", "turkiye"],
    "nl": ["holland"],
    "cz": ["czech republic", "czechia"],
    "ci": ["ivory coast"],
    "kr": ["korea", "south korea"],
    "kp": ["korea", "north korea"],
    "za": ["south africa"],
    "nz": ["new zealand"],
    "vn": ["viet nam"],
    "ps": ["palestine"],
    "mm": ["burma"],
    "mk": ["macedonia"],
    "sz": ["swaziland"],
    "cv": ["cabo verde"],
}

# Flags that are not country / subdivision flags, keyed by emoji (VS16-stripped).
SPECIAL_FLAG_ALIASES: dict[str, list[str]] = {
    "🏳🌈": ["lgbt", "lgbtq", "pride", "rainbow flag", "gay pride", "queer"],
    "🏴☠": ["pirate", "jolly roger", "pirate flag", "skull and crossbones flag"],
    "🏳⚧": ["trans", "transgender", "trans pride"],
    "🏁": ["race", "finish", "checkered flag", "racing"],
    "🚩": ["red flag", "warning flag"],
    "🏳": ["surrender", "peace flag"],
}

# Letters, buttons and other symbols people search for by their everyday names (keyed by VS16-stripped emoji).
SYMBOL_ALIASES: dict[str, list[str]] = {
    "🅰": ["letter a", "blood a", "a button"],
    "🅱": ["letter b", "blood b", "b button"],
    "🆎": ["ab", "blood ab", "ab button", "letter ab"],
    "🆑": ["cl", "clear", "cl button"],
    "🅾": ["letter o", "blood o", "o button"],
    "🅿": ["letter p", "parking", "p button"],
    "Ⓜ": ["letter m", "metro", "subway"],
    "🆘": ["sos", "help", "emergency", "sos button"],
    "🆗": ["ok", "okay", "ok button"],
    "🆕": ["new", "new button"],
    "🆓": ["free", "free button"],
    "🆒": ["cool", "cool button"],
    "🆙": ["up", "up button"],
    "🆚": ["vs", "versus"],
    "🆖": ["ng", "no good"],
    "🆔": ["id", "id button"],
    "ℹ": ["info", "information", "letter i"],
    "🔤": ["abc", "letters", "alphabet", "latin letters"],
    "🔠": ["uppercase", "capital letters", "letters", "caps", "abcd"],
    "🔡": ["lowercase", "small letters", "letters", "abcd"],
    "🔢": ["numbers", "1234", "input numbers"],
    "🔣": ["symbols", "input symbols"],
    "🔟": ["ten", "10", "number 10"],
    "#⃣": ["hash", "pound", "number sign", "hashtag", "octothorpe"],
    "*⃣": ["asterisk", "star key", "star"],
    "🈁": ["here", "koko"],
    "🈂": ["service charge", "sa"],
}

DIGIT_WORDS = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]

# Handpicked everyday search words for emoji whose official CLDR keywords do not include them.
EXTRA_ALIASES: dict[str, list[str]] = {
    "🧑‍💻": ["developer", "programmer", "coder", "dev", "engineer", "software engineer"],
    "👨‍💻": ["developer", "programmer", "coder", "dev", "engineer"],
    "👩‍💻": ["developer", "programmer", "coder", "dev", "engineer"],
    "🥷": ["ninja"],
    "🧑‍🎨": ["artist", "painter"],
    "👨‍🎨": ["artist", "painter"],
    "👩‍🎨": ["artist", "painter"],
    "🧑‍🍳": ["chef"],
    "👨‍🍳": ["chef"],
    "👩‍🍳": ["chef"],
    "🧑‍⚕️": ["doctor", "physician", "nurse"],
    "👨‍⚕️": ["doctor", "physician", "nurse"],
    "👩‍⚕️": ["doctor", "physician", "nurse"],
    "🦸": ["superhero", "hero"],
    "🧑‍🚀": ["astronaut", "cosmonaut"],
    "👨‍🚀": ["astronaut", "cosmonaut"],
    "👩‍🚀": ["astronaut", "cosmonaut"],
    "🏥": ["hospital", "clinic"],
    "🏢": ["office"],
    "🏰": ["castle"],
    "⛪": ["church"],
    "🏫": ["school"],
    "🏦": ["bank"],
    "🏨": ["hotel"],
    "🏠": ["house", "home"],
    "☝️": ["point", "pointing", "finger"],
    "👆": ["point", "pointing", "finger"],
    "👇": ["point", "pointing", "finger"],
    "👈": ["point", "pointing", "finger"],
    "👉": ["point", "pointing", "finger"],
    "🖕": ["middle finger", "finger", "fingers"],
    "🤞": ["fingers", "crossed fingers", "luck"],
    "🤏": ["pinch", "pinching", "tiny"],
    "✌️": ["peace", "victory", "v sign"],
    "👌": ["ok", "okay"],
    "👊": ["fist", "punch", "fist bump"],
    "✊": ["fist", "raised fist", "power"],
    "👋": ["wave", "waving", "hello", "hi", "bye"],
    "👏": ["clap", "clapping", "applause"],
    "👍": ["thumbs up", "thumb", "like"],
    "👎": ["thumbs down", "thumb", "dislike"],
}

# Everyday landmarks that should outrank their look-alikes when typed (keyed by VS16-stripped emoji).
POPULARITY_OVERRIDES: dict[str, int] = {
    "🏢": 62, "⛪": 58, "🏫": 58, "🏥": 58, "🏰": 58, "🏦": 56, "🏨": 56, "🕌": 54, "🛕": 54, "🕍": 54,
    "🏭": 54, "🏪": 54, "🏬": 54, "🏛": 54, "🗼": 56, "🗽": 56, "🗿": 54, "🥷": 58, "🦸": 58, "🦹": 54,
    "🆘": 90, "🅿": 58, "ℹ": 56, "🔤": 56, "🔠": 52, "🔡": 52, "🆓": 88, "🆕": 94, "🆒": 88, "🆗": 88, "🆙": 70,
    "🅰": 54, "🅱": 54, "🆎": 52, "🅾": 54, "Ⓜ": 54,
}

# Popularity per Unicode subgroup (everyday emoji outrank obscure ones). Curated entries override these (80-100).
GROUP_POPULARITY = {
    "Smileys & Emotion": 58,
    "People & Body": 50,
    "Animals & Nature": 50,
    "Food & Drink": 50,
    "Travel & Places": 48,
    "Activities": 46,
    "Objects": 45,
    "Symbols": 40,
    "Flags": 45,
}

SUBGROUP_POPULARITY = {
    # Smileys & Emotion
    "face-smiling": 62, "face-affection": 62, "face-tongue": 58, "face-hand": 58, "face-neutral-skeptical": 56,
    "face-sleepy": 55, "face-unwell": 55, "face-hat": 52, "face-glasses": 55, "face-concerned": 55,
    "face-negative": 55, "face-costume": 54, "cat-face": 54, "monkey-face": 52, "heart": 60, "emotion": 56,
    # People & Body
    "hand-fingers-open": 65, "hand-fingers-partial": 64, "hand-single-finger": 64, "hand-fingers-closed": 64,
    "hands": 63, "hand-prop": 56, "body-parts": 54, "person": 50, "person-gesture": 50, "person-role": 52,
    "person-fantasy": 50, "person-activity": 48, "person-sport": 48, "person-resting": 48, "family": 45,
    "person-symbol": 46,
    # Travel & Places
    "place-map": 48, "place-geographic": 50, "place-building": 55, "place-religious": 48, "place-other": 48,
    "transport-ground": 50, "transport-water": 48, "transport-air": 48, "hotel": 46, "time": 40,
    "sky & weather": 50,
    # Symbols
    "transport-sign": 38, "warning": 40, "arrow": 36, "religion": 35, "zodiac": 35, "av-symbol": 38, "gender": 35,
    "math": 36, "punctuation": 38, "currency": 38, "other-symbol": 40, "keycap": 46, "alphanum": 38,
    "geometric": 40,
    # Flags
    "flag": 50, "country-flag": 45, "subdivision-flag": 30,
}


# ---------------------------------------------------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------------------------------------------------

def tokens_from_name(name: str) -> list[str]:
    words = re.findall(r"[a-z0-9]+", name.lower())
    seen: set[str] = set()
    out: list[str] = []
    for w in words:
        if len(w) >= 2 and w not in STOP_WORDS and w not in seen:
            seen.add(w)
            out.append(w)
    return out


def strip_vs16(s: str) -> str:
    return s.replace(VS16, "")


def is_regional(cp: int) -> bool:
    return 0x1F1E6 <= cp <= 0x1F1FF


def tone_count(s: str) -> int:
    return sum(1 for c in s if ord(c) in SKIN_TONES)


def dedupe(items) -> list[str]:
    seen: set[str] = set()
    out: list[str] = []
    for item in items:
        item = item.strip().lower()
        if item and item not in seen:
            seen.add(item)
            out.append(item)
    return out


def usable_keyword(word: str) -> bool:
    """Drops decoration-only keywords such as '+1' or '1–2'; keeps real words and plain numbers like '100'."""
    word = word.lower()
    if len(word) < 2 and not word.isdigit():
        return False
    return bool(re.search(r"[a-z]", word)) or word.isdigit()


def fetch(url: str, dest: Path, offline: bool) -> str:
    if not dest.exists():
        if offline:
            sys.exit(f"offline mode: {dest} is missing")
        dest.parent.mkdir(parents=True, exist_ok=True)
        print(f"downloading {url}")
        req = urllib.request.Request(url, headers={"User-Agent": "emoji-catalog-generator"})
        with urllib.request.urlopen(req, timeout=60) as resp:
            dest.write_bytes(resp.read())
    return dest.read_text(encoding="utf-8")


# ---------------------------------------------------------------------------------------------------------------------
# Parsing
# ---------------------------------------------------------------------------------------------------------------------

LINE_RE = re.compile(r"^([0-9A-F ]+?)\s*;\s*fully-qualified\s*#\s*(\S+)\s+E([0-9]+\.[0-9]+)\s+(.*)$")


def parse_emoji_test(text: str):
    """Yields dicts {emoji, name, group, subgroup, version} for every fully-qualified, non-component entry."""
    group = subgroup = ""
    for line in text.splitlines():
        if line.startswith("# group:"):
            group = line.split(":", 1)[1].strip()
        elif line.startswith("# subgroup:"):
            subgroup = line.split(":", 1)[1].strip()
        else:
            m = LINE_RE.match(line)
            if not m or group == "Component":
                continue
            codepoints = [int(c, 16) for c in m.group(1).split()]
            emoji = "".join(chr(c) for c in codepoints)
            yield {
                "emoji": emoji,
                "name": m.group(4).strip(),
                "group": group,
                "subgroup": subgroup,
                "version": float(m.group(3)),
            }


class Annotations:
    """CLDR English annotations; keys often omit U+FE0F, so every lookup tries both forms."""

    def __init__(self, *payloads: dict):
        self.table: dict[str, dict] = {}
        for payload in payloads:
            for key, value in payload.items():
                self.table.setdefault(strip_vs16(key), value)

    def get(self, emoji: str) -> dict | None:
        return self.table.get(strip_vs16(emoji))


# ---------------------------------------------------------------------------------------------------------------------
# Build
# ---------------------------------------------------------------------------------------------------------------------

def default_popularity(group: str, subgroup: str) -> int:
    return SUBGROUP_POPULARITY.get(subgroup, GROUP_POPULARITY.get(group, 40))


def flag_iso(emoji: str) -> str | None:
    cps = [ord(c) for c in emoji]
    if len(cps) == 2 and all(is_regional(c) for c in cps):
        return "".join(chr(ord("a") + c - 0x1F1E6) for c in cps)
    return None


def build_auto_entry(rec: dict, ann: Annotations, iso_codes: set[str]) -> dict:
    emoji = rec["emoji"]
    cldr = ann.get(emoji) or {}
    tts = (cldr.get("tts") or [rec["name"]])[0].strip()
    name = tts.lower()
    group, subgroup = rec["group"], rec["subgroup"]
    popularity = default_popularity(group, subgroup)
    cldr_keywords = [k.lower() for k in cldr.get("default", []) if usable_keyword(k)]
    keywords: list[str]
    aliases: list[str] = []
    stripped = strip_vs16(emoji)

    iso = flag_iso(emoji)
    if iso is not None:
        # "flag: Ukraine" → ukraine, flag, "ukraine flag"; ISO code + demonyms as aliases.
        country = name.split(":", 1)[1].strip() if ":" in name else name
        # The country is both a keyword and a hand-picked alias: aliases are what as-you-type suggestions may use.
        keywords = dedupe([country, "flag", f"{country} flag"])
        aliases = dedupe([country, iso] + FLAG_ALIASES.get(iso, []))
    elif subgroup == "subdivision-flag":
        place = name.split(":", 1)[1].strip() if ":" in name else name
        keywords = dedupe([place, "flag", f"{place} flag"])
        aliases = dedupe(["gb", "uk"] if place == "england" else [])
    elif group == "Flags":
        keywords = dedupe(cldr_keywords + tokens_from_name(name))
        aliases = dedupe(SPECIAL_FLAG_ALIASES.get(stripped, []))
    elif subgroup == "keycap":
        label = name.split(":", 1)[1].strip() if ":" in name else name
        keywords = dedupe(["keycap", label] + [k for k in cldr_keywords if k != "keycap"])
        if label.isdigit() and len(label) == 1:
            digit = int(label)
            aliases = dedupe([DIGIT_WORDS[digit], f"number {digit}", f"digit {digit}"])
        aliases = dedupe(aliases + SYMBOL_ALIASES.get(stripped, []))
        keywords = dedupe(keywords + aliases)
    else:
        keywords = dedupe(cldr_keywords + tokens_from_name(name) + SYMBOL_ALIASES.get(stripped, []))
        aliases = dedupe(SYMBOL_ALIASES.get(stripped, []))

    aliases = dedupe(aliases + EXTRA_ALIASES.get(emoji, []) + EXTRA_ALIASES.get(emoji.replace(VS16, ""), []))
    if group != "Flags":
        # Two-letter ISO country codes belong to the flags: `de`, `pl`, `ua` must find 🇩🇪 🇵🇱 🇺🇦 first, not
        # "cinco de mayo".
        keywords = [k for k in keywords if k not in iso_codes]
    popularity = POPULARITY_OVERRIDES.get(stripped, popularity)
    return {
        "emoji": emoji,
        "name": name,
        "keywords": keywords,
        "aliases": aliases,
        "popularity": popularity,
    }


def generate(cache_dir: Path, offline: bool) -> None:
    emoji_text = fetch(EMOJI_TEST_URL, cache_dir / "emoji-test.txt", offline)
    ann = Annotations(
        json.loads(fetch(ANNOTATIONS_URL, cache_dir / "annotations.json", offline))["annotations"]["annotations"],
        json.loads(fetch(DERIVED_URL, cache_dir / "annotationsDerived.json", offline))["annotationsDerived"]["annotations"],
    )

    records = [r for r in parse_emoji_test(emoji_text) if r["version"] <= MAX_EMOJI_VERSION]

    # Split into base emoji and single-skin-tone variants; multi-tone combinations (couples, handshake pairs) are dropped.
    bases: list[dict] = []
    variants: dict[str, dict[int, str]] = {}  # stripped base sequence -> {tone codepoint: emoji}
    dropped_multi = 0
    for rec in records:
        tones = [ord(c) for c in rec["emoji"] if ord(c) in SKIN_TONES]
        if not tones:
            bases.append(rec)
        elif len(tones) == 1:
            key = strip_vs16("".join(c for c in rec["emoji"] if ord(c) not in SKIN_TONES))
            variants.setdefault(key, {})[tones[0]] = rec["emoji"]
        else:
            dropped_multi += 1

    iso_codes = {code for code in (flag_iso(r["emoji"]) for r in bases) if code}
    entries: dict[str, dict] = {}  # keyed by VS16-stripped emoji, insertion = Unicode CLDR order
    for rec in bases:
        entry = build_auto_entry(rec, ann, iso_codes)
        tone_map = variants.get(strip_vs16(rec["emoji"]), {})
        if all(t in tone_map for t in SKIN_TONES):
            entry["skinTones"] = [tone_map[t] for t in SKIN_TONES]
        entries[strip_vs16(rec["emoji"])] = entry

    # Merge hand-tuned entries on top: their name / keywords / aliases / popularity win.
    merged = 0
    missing: list[str] = []
    for emoji, details in CURATED.items():
        key = strip_vs16(emoji)
        name_tokens = tokens_from_name(details["name"])
        keywords = dedupe([k for k in details["keywords"]] + name_tokens)
        aliases = dedupe(list(details.get("aliases", [])) + EXTRA_ALIASES.get(emoji, []) + EXTRA_ALIASES.get(key, []))
        existing = entries.get(key)
        if existing is None:
            missing.append(emoji)
            entries[key] = {"emoji": emoji, "name": details["name"].lower(), "keywords": keywords,
                            "aliases": aliases, "popularity": details["popularity"]}
            continue
        merged += 1
        existing["name"] = details["name"].lower()
        existing["keywords"] = keywords
        existing["aliases"] = aliases
        existing["popularity"] = details["popularity"]

    out_entries = list(entries.values())
    out_path = Path(__file__).resolve().parent.parent / "Sources" / "EmojiPickerCore" / "Resources" / "emojis.json"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        "schemaVersion": 2,
        "source": {"emojiTest": "Unicode emoji-test.txt (entries up to E%.1f)" % MAX_EMOJI_VERSION, "annotations": "CLDR en"},
        "emojis": out_entries,
    }
    with out_path.open("w", encoding="utf-8") as f:
        json.dump(payload, f, ensure_ascii=False, indent=1)
        f.write("\n")

    toned = sum(1 for e in out_entries if "skinTones" in e)
    flags = sum(1 for e in out_entries if flag_iso(e["emoji"]))
    print(f"Base emojis: {len(out_entries)} ({merged} curated merged, {len(missing)} curated not in Unicode data: {missing})")
    print(f"Skin-tone capable: {toned}; selectable total: {len(out_entries) + 5 * toned}")
    print(f"Country flags (regional indicator pairs): {flags}; dropped multi-tone variants: {dropped_multi}")
    print(f"-> {out_path}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cache-dir", type=Path, default=Path(__file__).resolve().parent / ".cache")
    parser.add_argument("--offline", action="store_true", help="never download; require cached files")
    args = parser.parse_args()
    generate(args.cache_dir, args.offline)


if __name__ == "__main__":
    main()
