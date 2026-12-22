#!/usr/bin/env bash
set -euo pipefail

# Use WebUI's versioned models and functions without exporting admin credentials.
cd "$(dirname "$0")"
case "${1:-}" in
  chroma|director) source_file="$1.py" ;;
  persona-maker-12b) source_file=/dev/null ;;
  *) echo "Usage: bash install-webui.sh chroma|director|persona-maker-12b" >&2; exit 2 ;;
esac

# Read the local function as the invoking user.
# shellcheck disable=SC2024
sudo podman exec -i open-webui sh -c '
  export WEBUI_SECRET_KEY="$(cat "$WEBUI_SECRET_KEY_FILE")"
  exec python -c "$1" "$2"
' sh "$(cat <<'PY'
import asyncio
import sys

from open_webui.models.functions import FunctionForm, Functions
from open_webui.models.models import ModelForm, Models
from open_webui.models.users import Users


async def install_function(owner, kind, function):
    existing = await Functions.get_function_by_id(function.id)
    if existing and (existing.user_id != owner.id or existing.is_global or existing.type != kind):
        raise RuntimeError(f"Conflicting function {function.id}")

    if not existing:
        await Functions.insert_new_function(owner.id, kind, function)
    elif existing.content != function.content:
        await Functions.update_function_by_id(function.id, {"content": function.content})
    if not existing or not existing.is_active:
        await Functions.update_function_by_id(function.id, {"is_active": True})


async def install():
    owner = await Users.get_first_user()
    if not owner or owner.role != "admin":
        raise RuntimeError("Expected the original WebUI administrator")

    if sys.argv[1] == "persona-maker-12b":
        model_id = sys.argv[1]
        current = await Models.get_model_by_id(model_id)
        if current and (current.user_id != owner.id or current.base_model_id is not None):
            raise RuntimeError(f"Conflicting preset {model_id}")

        # WebUI injects native tools on browser requests. Persona Maker's ChatML
        # template cannot render them, even when the user selects no tools.
        model = ModelForm.model_validate(current.model_dump()) if current else ModelForm(
            id=model_id, name=model_id, base_model_id=None, meta={}, params={}
        )
        model.meta.capabilities = {**(model.meta.capabilities or {}), "builtin_tools": False}
        model.params.function_calling = "legacy"
        if not current:
            await Models.insert_new_model(model, owner.id)
        elif model != ModelForm.model_validate(current.model_dump()):
            await Models.update_model_by_id(model.id, model)
        return

    params = {"function_calling": "legacy", "compact_token_threshold": 18000}
    if sys.argv[1] == "director":
        function = FunctionForm(
            id="creative_director", name="Director", content=sys.stdin.read(), meta={}
        )
        current = await Models.get_model_by_id(function.id)
        if current and (current.user_id != owner.id or current.base_model_id is not None):
            raise RuntimeError(f"Conflicting preset {function.id}")
        await install_function(owner, "pipe", function)
        # The pipe owns its model ID. WebUI reads compaction settings from the matching row.
        tts = {"voice": "director"}
        if not current:
            model = ModelForm(
                id=function.id,
                name=function.name,
                base_model_id=None,
                meta={"description": "Guide the cast through up to three scenes. Pause for major choices.", "tts": tts},
                params=params,
            )
            await Models.insert_new_model(model, owner.id)
        elif not (current.meta.model_dump().get("tts") or {}).get("voice"):
            data = current.model_dump()
            data["meta"]["tts"] = tts
            await Models.update_model_by_id(current.id, ModelForm.model_validate(data))
        return

    function = FunctionForm(
        id="chroma_illustration", name="Chroma illustration", content=sys.stdin.read(), meta={}
    )
    model = ModelForm(
        id="illustrated",
        name="Illustrated",
        base_model_id="creative-12b",
        meta={"filterIds": [function.id], "description": "Illustrate each reply with Chroma on Ash."},
        params=params,
    )
    current = await Models.get_model_by_id(model.id)
    if current and (
        current.user_id != owner.id or current.base_model_id != model.base_model_id
        or function.id not in (current.meta.model_dump().get("filterIds") or [])
    ):
        raise RuntimeError(f"Conflicting preset {model.id}")
    await install_function(owner, "filter", function)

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
)" "$1" < "$source_file"
