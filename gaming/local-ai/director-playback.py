"""Keep action boundaries in Director speech on the pinned WebUI frontend."""

from pathlib import Path

# getMessageContentParts removes Markdown before requesting speech. Protect
# emphasis only in its speech input. The saved message and rendered text stay intact.
chunks = Path("/app/build/_app/immutable/chunks")
for filename, call, model, content in (
    # ResponseMessage.svelte (Read Aloud and auto-playback)
    ("2L2bYwAp.js", "Mn", "e(s).model", "$e"),
    # Chat.svelte (current-chat voice overlay)
    ("D8frdpU6.js", "S1", "C.model", 'fi(C?.output)||Zl(C?.content??"")'),
):
    path = chunks / filename
    source = path.read_text()
    original = f"{call}({content},"
    patched = f'{call}({model}==="creative_director"?({content}).replaceAll("*","∗"):{content},'
    if patched in source:
        continue
    if source.count(original) != 1:
        raise RuntimeError(
            f"Review Director playback for the new WebUI build in {filename}"
        )
    path.write_text(source.replace(original, patched))
