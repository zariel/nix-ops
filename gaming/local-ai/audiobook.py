"""Director's speech adapter, served inside the pinned Kokoro container."""

import re
from zlib import crc32

from api.src.main import app, protected
from api.src.routers.openai_compatible import create_speech, list_models, list_voices
from api.src.structures.schemas import OpenAISpeechRequest
from fastapi import Header, Request

_NARRATOR = "af_heart"
_CAST = (
    "am_puck",
    "am_michael",
    "bf_emma",
    "af_sarah",
    "af_nicole",
    "bm_george",
    "am_fenrir",
    "af_bella",
    "bf_isabella",
    "bm_fable",
)
_QUOTE = re.compile(r'["“]([^"“”\n]+)["”]')
_ACTION = re.compile(r"\*([^*\n]+)\*")
_NAME = r"(?!He\b|She\b|They\b|It\b|The\b|Then\b|As\b|You\b|His\b|Her\b)([A-Z][\w’-]+)"
_ATTRIBUTION = re.compile(
    rf"\b{_NAME}\s+(said|says|asks?|asked|replied|replies|answers?|answered|calls?|called|"
    r"whispers?|whispered|murmurs?|murmured|shouts?|shouted|cried|cries|yells?|yelled|"
    r"warned|added|continued|explained|sighed|muttered)\b"
)


def _narrate(text: str) -> str:
    # Only the adapter may insert Kokoro control tags. WebUI already strips most Markdown.
    text = re.sub(r"\[[^\]\n]*:[^\]\n]*\]", "", text)
    text = re.sub(r"(?m)^\s*[-*_]{3,}\s*$", "", text)
    text = text.replace("∗", "*").translate(str.maketrans("", "", "_`[]"))
    actions = _ACTION.split(text)
    roleplay = len(actions) > 1 and not _QUOTE.search(text)
    if roleplay:
        # Actions are narration. The unmarked spans between them are spoken.
        # Pad to use the same alternating narration/speech order as quoted prose.
        parts = ["", *actions, ""]
        player = re.match(r"(?:I\b|My\b)", actions[1].lstrip())
    else:
        parts = _QUOTE.split(text.replace("*", ""))
    output = []
    # Director starts a new paragraph for each speaker, often with an action.
    subject = re.match(rf"{_NAME}(?:\s+[a-z]|:)", parts[0].lstrip())
    name = subject[1] if subject else None
    for i, part in enumerate(parts):
        if not i % 2:
            # Kokoro resets the rate at each voice change, including after dialogue.
            if part.strip():
                output.append(f"[rate:0.90]{part}")
            continue

        part = part.strip()
        if not part:
            continue
        before = parts[i - 1].rstrip(" ,:\t")
        if roleplay:
            voice = "am_michael" if player else "af_bella"
            cue = before.lower()
        else:
            after = parts[i + 1].lstrip(" ,\t")
            # In 'Nell said, "Wait." Finn replied, "Why?"' the second attribution
            # belongs to the next quote. Prefer the cue immediately before this one.
            cues = list(_ATTRIBUTION.finditer(before))
            speaker = cues[-1] if cues else None
            if not speaker or speaker.end() != len(before):
                speaker = _ATTRIBUTION.match(after) or speaker

            # Paragraphs arrive independently and may be replayed out of order.
            # A name must select the same voice without keeping a conversation on the server.
            voice = "af_bella"
            cue = ""
            if speaker:
                name, cue = speaker.groups()
            if name:
                voice = _CAST[crc32(name.casefold().encode()) % len(_CAST)]

        rate = 1.0
        if re.search(r"\b(whisper|murmur|sigh|mutter)", cue) or part.endswith(
            ("…", "...")
        ):
            rate = 0.90
        elif re.search(r"\b(shout|call|yell|cries|cried|cry)", cue) or part.endswith(
            "!"
        ):
            rate = 1.08

        output.append(
            f"[pause:0.18s][voice:{voice}][rate:{rate}]{part}[pause:0.22s][voice:{_NARRATOR}]"
        )
    return "".join(output).strip()


# Keep the original /v1 API intact, including its authentication and request limits.
app.get("/webui/models", dependencies=protected)(list_models)


@app.get("/webui/audio/voices", dependencies=protected)
async def voices():
    result = await list_voices()
    result["voices"].append({"id": "director", "name": "Director audiobook"})
    return result


@app.post("/webui/audio/speech", dependencies=protected)
async def speech(
    request: OpenAISpeechRequest,
    client_request: Request,
    x_raw_response: str | None = Header(None),
):
    if request.voice == "director":
        request.voice = _NARRATOR
        request.speed = 0.95
        request.allow_voice_tags = True
        request.ssml = False
        request.input = _narrate(request.input) or "[pause:0.5s]"
    return await create_speech(request, client_request, x_raw_response)
