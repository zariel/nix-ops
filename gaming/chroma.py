"""Open WebUI outlet for the Illustrated preset."""

import asyncio
import os
import random
import secrets
import ssl
from pathlib import Path

import aiohttp
from open_webui.models.users import UserModel
from open_webui.routers.images import upload_image


def workflow(prompt):
    return {
        "1": {"class_type": "UnetLoaderGGUF", "inputs": {"unet_name": "chroma.gguf"}},
        "2": {
            "class_type": "CLIPLoaderGGUF",
            "inputs": {"clip_name": "t5.gguf", "type": "chroma"},
        },
        "3": {"class_type": "VAELoader", "inputs": {"vae_name": "ae.safetensors"}},
        "4": {
            "class_type": "CLIPTextEncode",
            "inputs": {"clip": ["2", 0], "text": prompt},
        },
        "5": {"class_type": "CLIPTextEncode", "inputs": {"clip": ["2", 0], "text": ""}},
        "6": {
            "class_type": "EmptySD3LatentImage",
            "inputs": {"width": 512, "height": 512, "batch_size": 1},
        },
        "7": {
            "class_type": "KSampler",
            "inputs": {
                "model": ["1", 0],
                "positive": ["4", 0],
                "negative": ["5", 0],
                "latent_image": ["6", 0],
                "seed": secrets.randbits(32),
                "steps": 24,
                "cfg": 4.0,
                "sampler_name": "euler",
                "scheduler": "simple",
                "denoise": 1.0,
            },
        },
        "8": {
            "class_type": "VAEDecode",
            "inputs": {"samples": ["7", 0], "vae": ["3", 0]},
        },
        "9": {"class_type": "PreviewImage", "inputs": {"images": ["8", 0]}},
    }


async def scene_prompt(reply, model):
    # Keep the visual description out of the response stream and TTS input.
    async with (
        aiohttp.ClientSession(
            timeout=aiohttp.ClientTimeout(total=90, connect=5), raise_for_status=True
        ) as client,
        client.post(
            os.environ["OPENAI_API_BASE_URL"].rstrip("/") + "/chat/completions",
            json={
                "model": model,
                "messages": [
                    {
                        "role": "system",
                        "content": "Describe a single illustration of the following text. Include subjects, setting, composition and lighting. Return only the visual description in English, under 100 words.",
                    },
                    {"role": "user", "content": reply[:4000]},
                ],
                "max_tokens": 180,
                "stream": False,
            },
        ) as response,
    ):
        prompt = (await response.json())["choices"][0]["message"]["content"].strip()
        return prompt[:1500] or reply[:1500]


async def render(prompt, status):
    data_dir = Path("/app/backend/data")
    password = (data_dir / ".comfyui-password").read_text().strip()
    tls = ssl.create_default_context(cafile=str(data_dir / ".comfyui-ca.crt"))
    async with aiohttp.ClientSession(
        base_url="https://ash.cbannister.casa:8188",
        headers={"Authorization": aiohttp.encode_basic_auth("open-webui", password)},
        connector=aiohttp.TCPConnector(ssl=tls),
        timeout=aiohttp.ClientTimeout(total=20, connect=5),
        raise_for_status=True,
    ) as client:
        client_id = secrets.token_hex(16)
        async with client.ws_connect("/ws", params={"clientId": client_id}) as ws:
            # Subscribe before submission so a fast job cannot finish unnoticed.
            # A timeout after submission is ambiguous. Never resubmit the job.
            async with client.post(
                "/prompt", json={"prompt": workflow(prompt), "client_id": client_id}
            ) as response:
                job = (await response.json())["prompt_id"]
            await status("Queued on Ash")

            delay = 1
            while True:
                if not ws.closed:
                    try:
                        event = await ws.receive(timeout=10)
                        if event.type == aiohttp.WSMsgType.TEXT:
                            packet = event.json()
                            data = packet["data"]
                            if data.get("prompt_id") == job:
                                if packet["type"] == "execution_start":
                                    await status("Preparing models on Ash")
                                elif (
                                    packet["type"] == "progress"
                                    and str(data.get("node")) == "7"
                                ):
                                    await status(
                                        f"Generating image · step {data['value']}/{data['max']}"
                                    )
                                elif (
                                    packet["type"] == "executing"
                                    and data.get("node") == "8"
                                ):
                                    await status("Decoding image on Ash")
                                if packet["type"] not in {
                                    "execution_error",
                                    "execution_success",
                                    "execution_interrupted",
                                }:
                                    continue
                            else:
                                continue
                    except (TimeoutError, aiohttp.ClientConnectionError):
                        pass
                # Query only this job if progress stops or the socket disconnects.
                try:
                    async with client.get(f"/history/{job}") as response:
                        result = (await response.json()).get(job)
                except (aiohttp.ClientConnectionError, TimeoutError):
                    result = None
                if result:
                    break
                await asyncio.sleep(random.uniform(delay / 2, delay))
                delay = min(delay * 2, 5)

        if result["status"]["status_str"] != "success":
            for kind, detail in result["status"].get("messages", []):
                if kind == "execution_interrupted":
                    await status("Generation interrupted on Ash", True)
                    return None
                if kind == "execution_error":
                    error = detail.get("exception_type", "")
                    if (
                        "OutOfMemory" in error
                        or "out of memory"
                        in detail.get("exception_message", "").lower()
                    ):
                        await status("Ash ran out of memory during generation", True)
                        return None
            await status(f"Generation failed on Ash · job {job}", True)
            return None
        await status("Downloading illustration from Ash")
        image = result["outputs"]["9"]["images"][0]
        params = {key: image[key] for key in ("filename", "subfolder", "type")}
        async with client.get("/view", params=params) as response:
            if response.content_type != "image/png":
                raise ValueError("Expected a PNG from ComfyUI")
            return await response.read()


class Filter:
    async def outlet(self, body, __request__, __user__, __model__, __event_emitter__):
        message = body["messages"][-1]
        if (
            not __event_emitter__
            or message["role"] != "assistant"
            or message.get("id") != body["id"]
            or not message.get("content")
            or message.get("finish_reason") in ("error", "cancelled")
        ):
            return body

        stage = "Preparing illustration"

        async def status(description, done=False):
            nonlocal stage
            stage = description
            await __event_emitter__(
                {"type": "status", "data": {"description": description, "done": done}}
            )

        try:
            await status("Extracting scene")
            reply = message["content"]
            try:
                prompt = await scene_prompt(reply, __model__["info"]["base_model_id"])
            except (
                aiohttp.ClientError,
                TimeoutError,
                KeyError,
                IndexError,
                ValueError,
                TypeError,
                AttributeError,
            ):
                await status("Scene extraction unavailable · using reply text")
                prompt = reply[:1500]

            await status("Connecting to Ash")
            async with asyncio.timeout(600):
                png = await render(prompt, status)
            if png is None:
                return body

            await status("Uploading illustration to WebUI")
            metadata = {"chat_id": body["chat_id"], "message_id": body["id"]}
            async with asyncio.timeout(45):
                _, image = await upload_image(
                    __request__, png, "image/png", metadata, UserModel(**__user__)
                )
            # Native attachments leave both plain and structured speech text untouched.
            await __event_emitter__(
                {"type": "files", "data": {"files": [{"type": "image", **image}]}}
            )
            await status("Illustration ready", True)
        except TimeoutError:
            await status(f"{stage} · timed out", True)
        except aiohttp.ClientResponseError as error:
            await status(f"{stage} · HTTP {error.status}", True)
        except aiohttp.ClientSSLError:
            await status(f"{stage} · TLS verification failed", True)
        except aiohttp.ClientConnectionError:
            await status(f"{stage} · connection unavailable", True)
        except Exception as error:  # noqa: BLE001 - never include prompts or raw backend errors.
            await status(f"{stage} · failed ({type(error).__name__})", True)
        return body
