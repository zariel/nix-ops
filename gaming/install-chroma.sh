#!/usr/bin/env bash
set -euo pipefail

# Use WebUI's versioned models and functions without exporting admin credentials.
cd "$(dirname "$0")"
# Read the local filter as the invoking user.
# shellcheck disable=SC2024
sudo podman exec -i open-webui sh -c '
  export WEBUI_SECRET_KEY="$(cat "$WEBUI_SECRET_KEY_FILE")"
  exec python -c "$1"
' sh "$(cat <<'PY'
import asyncio
import sys

from open_webui.models.functions import FunctionForm, Functions
from open_webui.models.models import ModelForm, Models
from open_webui.models.users import Users


async def install():
    owner = await Users.get_first_user()
    if not owner or owner.role != "admin":
        raise RuntimeError("Expected the original WebUI administrator")

    function = FunctionForm(
        id="chroma_illustration", name="Chroma illustration", content=sys.stdin.read(), meta={}
    )
    model = ModelForm(
        id="illustrated",
        name="Illustrated",
        base_model_id="creative-12b",
        meta={"filterIds": [function.id], "description": "Illustrate each reply with Chroma on Ash."},
        params={"function_calling": "legacy", "compact_token_threshold": 18000},
    )
    current = await Models.get_model_by_id(model.id)
    if current and (
        current.user_id != owner.id or current.base_model_id != model.base_model_id
        or function.id not in (current.meta.model_dump().get("filterIds") or [])
    ):
        raise RuntimeError(f"Conflicting preset {model.id}")
    existing = await Functions.get_function_by_id(function.id)
    if existing and (existing.user_id != owner.id or existing.is_global or existing.type != "filter"):
        raise RuntimeError(f"Conflicting function {function.id}")

    if not existing:
        await Functions.insert_new_function(owner.id, "filter", function)
    elif existing.content != function.content:
        await Functions.update_function_by_id(function.id, {"content": function.content})
    if not existing or not existing.is_active:
        await Functions.update_function_by_id(function.id, {"is_active": True})

    if not current:
        await Models.insert_new_model(model, owner.id)
    else:
        # Remove only the installed scene instruction. Preserve operator settings.
        params = current.params.model_dump()
        instruction = (
            "After each answer, append [Scene: one concise visual description]. "
            "Describe a single illustration of your answer, including subjects, setting, "
            "composition and lighting. Write the description in English, under 100 words."
        )
        if params.get("system") == instruction:
            del params["system"]
            data = current.model_dump()
            data["params"] = params
            await Models.update_model_by_id(model.id, ModelForm.model_validate(data))


asyncio.run(install())
PY
)" < chroma.py
