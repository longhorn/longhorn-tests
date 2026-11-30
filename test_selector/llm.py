"""Thin Bedrock backend. Authentication and model come from the same place Claude Code
uses: the `env` block (AWS_PROFILE, AWS_REGION, ANTHROPIC_MODEL ...) and `awsAuthRefresh`
of its settings.json. Explicit environment variables win over the file."""
import json
import os
import subprocess
import time
from pathlib import Path

import boto3
from botocore.config import Config
from botocore.exceptions import BotoCoreError, ClientError

DEFAULT_MODEL = "eu.anthropic.claude-sonnet-5-5"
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
        self.usage = {"inputTokens": 0, "outputTokens": 0, "cacheReadInputTokens": 0, "cacheWriteInputTokens": 0, "requests": 0}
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

    def converse(self, system_text, messages, tools, tool_choice=None, max_tokens=32000):
        """Deterministic as far as the API allows: temperature 0, and the answer is a forced tool call."""
        system = [{"text": system_text}, {"cachePoint": {"type": "default"}}]  # reused by every batch
        tool_config = {"tools": tools}
        if tool_choice:
            tool_config["toolChoice"] = {"tool": {"name": tool_choice}}
        kwargs = dict(modelId=self.model_id, system=system, messages=messages, toolConfig=tool_config,
                      inferenceConfig={"maxTokens": max_tokens, "temperature": 0})
        for attempt in range(6):
            try:
                resp = self.client.converse(**kwargs)
                self.usage["requests"] += 1
                for k in self.usage:
                    self.usage[k] += resp.get("usage", {}).get(k, 0)
                print("  usage: " + ", ".join(f"{k}={resp.get('usage', {}).get(k, 0)}" for k in list(self.usage)[:4]))
                return resp
            except ClientError as e:
                code, msg = e.response["Error"]["Code"], e.response["Error"]["Message"]
                if code in AUTH_ERRORS and self._refresh_auth():
                    continue
                if code == "ValidationException" and "tool_choice" in msg and "toolChoice" in tool_config:
                    del tool_config["toolChoice"]  # model cannot force a tool; _ask re-prompts instead
                    continue
                if code == "ValidationException" and "temperature" in msg.lower() and "temperature" in kwargs["inferenceConfig"]:
                    del kwargs["inferenceConfig"]["temperature"]  # model does not accept it
                    continue
                if code in ("ThrottlingException", "ModelTimeoutException", "ServiceUnavailableException") and attempt < 5:
                    time.sleep(2 ** attempt * 5)
                    continue
                raise
            except BotoCoreError:  # e.g. expired SSO token
                if self._refresh_auth():
                    continue
                raise
