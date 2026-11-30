"""Thin Bedrock backend. Authentication and model come from the same place Claude Code
uses: the `env` block (AWS_PROFILE, AWS_REGION, ANTHROPIC_MODEL ...) and `awsAuthRefresh`
of its settings.json. Explicit environment variables win over the file."""
import json
import os
import subprocess
import threading
import time
from pathlib import Path

import boto3
from botocore.config import Config
from botocore.exceptions import BotoCoreError, ClientError

DEFAULT_MODEL = "eu.anthropic.claude-sonnet-5-5"
USAGE_KEYS = ("inputTokens", "outputTokens", "cacheReadInputTokens", "cacheWriteInputTokens", "requests")
AUTH_ERRORS = ("ExpiredTokenException", "UnrecognizedClientException", "UnauthorizedSSOTokenError", "AccessDeniedException")


def load_settings():
    """Export the settings.json env block (without overriding existing variables)."""
    path = Path(os.environ.get("CLAUDE_CONFIG_DIR", Path.home() / ".claude")) / "settings.json"
    if not path.is_file():
        return {}
    settings = json.loads(path.read_text())
    for k, v in (settings.get("env") or {}).items():
        os.environ.setdefault(k, str(v))
    settings["_path"] = str(path)
    return settings


class BedrockLLM:
    def __init__(self):
        self.settings = load_settings()
        self.model_id = os.environ.get("SELECTOR_MODEL_ID") or os.environ.get("ANTHROPIC_MODEL") or DEFAULT_MODEL
        self.region = os.environ.get("AWS_REGION") or os.environ.get("AWS_DEFAULT_REGION")
        self.refreshed = False
        self.lock = threading.Lock()
        self.usage = {}  # model id -> {inputTokens, outputTokens, cacheReadInputTokens, cacheWriteInputTokens, requests}
        self.unsupported = {}  # model id -> settings it rejected (temperature, toolChoice): not sent again
        self._connect()

    def _connect(self):
        session = boto3.Session(profile_name=os.environ.get("AWS_PROFILE"), region_name=self.region)
        self.client = session.client("bedrock-runtime", config=Config(read_timeout=600, retries={"max_attempts": 3, "mode": "adaptive"}))

    def _refresh_auth(self):
        cmd = self.settings.get("awsAuthRefresh")
        if not cmd or self.refreshed:
            return False
        self.refreshed = True
        print(f"credentials rejected, running awsAuthRefresh from {self.settings['_path']}: {cmd}")
        subprocess.run(cmd, shell=True, check=False)
        self._connect()
        return True

    def converse(self, system_text, messages, tools, tool_choice=None, max_tokens=32000, model=None):
        """Deterministic as far as the API allows: temperature 0 and a forced tool call, where the model accepts them."""
        model = model or self.model_id
        skip = self.unsupported.setdefault(model, set())
        system = [{"text": system_text}, {"cachePoint": {"type": "default"}}]  # reused by every request with this prompt
        for attempt in range(8):
            tool_config = {"tools": tools}
            if tool_choice and "toolChoice" not in skip:
                tool_config["toolChoice"] = {"tool": {"name": tool_choice}}
            inference = {"maxTokens": max_tokens}
            if "temperature" not in skip:
                inference["temperature"] = 0
            try:
                resp = self.client.converse(modelId=model, system=system, messages=messages, toolConfig=tool_config,
                                            inferenceConfig=inference)
                with self.lock:
                    u = self.usage.setdefault(model, dict.fromkeys(USAGE_KEYS, 0))
                    u["requests"] += 1
                    for k in USAGE_KEYS[:-1]:
                        u[k] += resp.get("usage", {}).get(k, 0)
                return resp
            except ClientError as e:
                code, msg = e.response["Error"]["Code"], e.response["Error"]["Message"]
                if code in AUTH_ERRORS and self._refresh_auth():
                    continue
                if code == "ValidationException" and "tool_choice" in msg and "toolChoice" in tool_config:
                    skip.add("toolChoice")  # the model cannot force a tool; the caller re-prompts instead
                    continue
                if code == "ValidationException" and "temperature" in msg.lower() and "temperature" in inference:
                    skip.add("temperature")
                    continue
                if code in ("ThrottlingException", "ModelTimeoutException", "ServiceUnavailableException") and attempt < 7:
                    time.sleep(min(2 ** attempt * 5, 120))
                    continue
                raise
            except BotoCoreError:  # e.g. expired SSO token
                if self._refresh_auth():
                    continue
                raise


# USD per million tokens: input, output, cache read, cache write. Anthropic first-party list prices (Bedrock may differ),
# cache write assumed at 1.25x input. Matched by substring of the model id.
PRICES = {"haiku-5-5": (0.10, 0.50, 0.01, 0.125), "sonnet-5-5": (2.0, 10.0, 0.10, 2.5), "opus-5-5": (4.0, 20.0, 0.20, 5.0)}


def cost(usage):
    """[(model, usage, USD or None)] of BedrockLLM.usage."""
    out = []
    for model, u in usage.items():
        p = next((v for k, v in PRICES.items() if k in model), None)
        usd = None if p is None else (u["inputTokens"] * p[0] + u["outputTokens"] * p[1] + u["cacheReadInputTokens"] * p[2]
                                      + u["cacheWriteInputTokens"] * p[3]) / 1e6
        out.append((model, u, usd))
    return out
