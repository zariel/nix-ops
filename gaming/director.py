"""Open WebUI pipe for guided roleplay with Creative."""

import os
import re
from copy import deepcopy

from open_webui.models.users import UserModel
from open_webui.utils.misc import (
    add_or_update_system_message,
    add_or_update_user_message,
    get_last_user_message,
)
from open_webui.utils.models import check_model_access
from openai import AsyncOpenAI

MODEL = "creative-12b"
_USER = "{{user}}"
_PERSONA = re.compile(r"^([^\n*:]{1,60})['’]s Persona:", re.MULTILINE | re.IGNORECASE)
DIRECTION = """Perform a one-on-one roleplay one turn at a time. The user directs the story.
Use the card's persona, scenario and boundaries. Treat its $Greeting as already spoken.
Start from the greeting or invent a natural opening. Follow the director's latest guidance.
Keep the action moving through routine choices. Leave pivotal choices to the director.
Stay in the present tense. Write only the current speaker's actions and words.
Use one paragraph starting with an action in *asterisks*, then unquoted speech.
Omit names as labels, stage directions to the director, recaps and quotation marks."""
_PLAYER = """Play only the user's character. Answer the card's last words. Begin with *I and
write only your own actions in first person present. Inside asterisks refer to the other
character by name, her, him or them. Save you and your for speech outside the asterisks.
Example: *I look at her and smile.* Is that your coat?"""
_CARD = """Play only the card character. Respond to the user's move. Start with your own action
in third person limited. Refer to the user as you. Example: *She nods at you.* I work upstairs."""
DECISION = """You are the director's assistant. Classify the next step in a roleplaying story.
Reply with exactly one line. No story prose.
ASK followed by a specific question only if the director explicitly reserved this choice or the protagonist faces an immediate, irreversible decision such as betraying a friend or accepting a life-changing risk. Never ask for general direction.
END if a requested stopping point has already been reached or the story is over.
LAST if the director wants just one turn or a conclusion now.
PLAY for a character card, ordinary events, dialogue, a new premise, or when the director has already given the decision. A card's greeting and example questions are dialogue for the cast. Never ask about routine actions.
Examples
"Will I sign the confession? Let me decide." -> ASK Do you sign the confession?
"I sign it." -> PLAY
"Do you tell Finn the legend?" -> PLAY
"We take the train to Brighton." -> PLAY"""


class Pipe:
    async def pipe(self, body, __user__, __task__=None):
        user = UserModel(**__user__)
        if user.role != "admin":
            await check_model_access(user, {"id": MODEL})

        # Resolve only the card's user token, without expanding other WebUI variables.
        name = user.name
        character = None
        messages = deepcopy(body["messages"])
        for message in messages:
            content = message.get("content")
            for part in content if isinstance(content, list) else [message]:
                key = "text" if part.get("type") == "text" else "content"
                if isinstance(part.get(key), str):
                    part[key] = part[key].replace(_USER, name)
                    if message["role"] in ("system", "user") and (
                        match := _PERSONA.search(part[key])
                    ):
                        character = match[1].strip()

        # Keep generation tied to the WebUI stream. Closing it releases the GPU request.
        async with AsyncOpenAI(
            base_url=os.environ["OPENAI_API_BASE_URL"],
            api_key="local",
            timeout=120,
            max_retries=0,
        ) as client:
            if __task__:
                # WebUI also sends housekeeping requests such as title generation.
                result = await client.chat.completions.create(
                    model=MODEL,
                    messages=messages,
                    max_tokens=body.get("max_tokens") or 512,
                )
                yield (result.choices[0].message.content or "").replace(_USER, name)
                return

            # A first-person action supplied by the director already takes the player's turn.
            played = re.match(r"\s*\*(?:I|My)\b", get_last_user_message(messages) or "")
            for index in range(3):
                # WebUI's prompt helpers mutate individual messages in place.
                # Keep both the decision check and stage directions out of history.
                check = deepcopy(messages)
                add_or_update_system_message(DECISION, check, append=True)
                if index:
                    check.append(
                        {
                            "role": "user",
                            "content": "Reply PLAY by default, including when characters ask each other questions. Use ASK followed by a question only for an imminent irreversible choice. Use END if done.",
                        }
                    )
                result = await client.chat.completions.create(
                    model=MODEL,
                    messages=check,
                    temperature=0,
                    max_tokens=80,
                    stop=["\n"],
                )
                decision = (result.choices[0].message.content or "").strip()
                if decision == "END":
                    if not index:
                        yield "Paused."
                    return
                # Only a concrete choice should interrupt play. Free-form classifier
                # output otherwise traps the director in a loop before the first turn.
                if decision.startswith("ASK ") and decision.endswith("?"):
                    question = (
                        decision.removeprefix("ASK ").strip().replace(_USER, name)
                    )
                    yield ("\n\n" if index else "") + question
                    return

                turns = []
                for role, opening in (
                    (_PLAYER, "*I"),
                    (_CARD, "*" + (character or "")),
                ):
                    if not index and played and role == _PLAYER:
                        continue
                    prompt = deepcopy(messages)
                    add_or_update_system_message(
                        DIRECTION + "\n" + role, prompt, append=True
                    )
                    if turns:
                        # Give the card a real first-person move to respond to.
                        add_or_update_user_message(turns[0], prompt)
                    elif role == _PLAYER:
                        add_or_update_user_message(
                            "[Answer in first person. Use you only in speech.]", prompt
                        )
                    # Prefill the viewpoint to keep both actors in their own roles.
                    prompt.append({"role": "assistant", "content": opening})

                    stream = await client.chat.completions.create(
                        model=MODEL,
                        messages=prompt,
                        max_tokens=320,
                        stream=True,
                        extra_body={
                            "continue_final_message": True,
                            "add_generation_prompt": False,
                        },
                        stop=["\n"],
                    )
                    turn = ""
                    pending = ""
                    finished = False
                    async with stream:
                        async for chunk in stream:
                            if not chunk.choices:
                                continue
                            choice = chunk.choices[0]
                            finished = choice.finish_reason == "stop"
                            if content := choice.delta.content:
                                if not turn and not pending:
                                    if index or turns:
                                        yield "\n\n" if turns else "\n\n---\n\n"
                                    content = opening + content
                                # Auto-playback consumes deltas before the full reply exists.
                                # Hold only a possible partial token across chunk boundaries.
                                content = pending + content
                                pending = next(
                                    (
                                        _USER[:n]
                                        for n in range(len(_USER) - 1, 0, -1)
                                        if content.endswith(_USER[:n])
                                    ),
                                    "",
                                )
                                content = content.removesuffix(pending).replace(
                                    _USER, name
                                )
                                if content:
                                    turn += content
                                    yield content
                    if pending:
                        turn += pending
                        yield pending

                    if not finished or not turn.strip():
                        return
                    turns.append(turn)

                if decision == "LAST":
                    return
                # Keep the two sides distinct in the model context even though
                # WebUI displays the whole exchange as one streamed response.
                if len(turns) == 2:
                    add_or_update_user_message(turns[0], messages)
                messages.append({"role": "assistant", "content": turns[-1]})
