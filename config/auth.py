"""Custom auth para LiteLLM proxy (modo sem DB).

Lê tokens de um arquivo YAML (config.yaml por padrão, ou o caminho em
LITELLM_AUTH_PATH). Aceita também a master key do .env como admin global.

Cada token é uma entrada de dicionário no bloco `auth.tokens`:

    auth:
      tokens:
        "sk-alice-xxx":
          user_id: alice
          user_role: internal_user
          models: ["minimax/*"]          # aliases permitidos; [] = todos
          mcp_servers: ["yooga"]         # MCPs permitidos; [] = todos

O cache é invalidado por mtime: editar o arquivo é refletido na próxima
requisição, sem reiniciar o container.
"""

from __future__ import annotations

import fnmatch
import json
import os
from pathlib import Path
from typing import Any

import yaml
from litellm.models.object_permission import LiteLLM_ObjectPermissionTable
from litellm.proxy._types import UserAPIKeyAuth

# Caminho do arquivo com o bloco `auth.tokens`. Aponta para config.yaml por
# padrão; pode ser sobrescrito por env (ex: secrets/auth.yaml gitignored).
AUTH_PATH = Path(os.environ.get("LITELLM_AUTH_PATH", "/app/config.yaml"))

# Master key do .env — sempre tratada como admin (acesso total).
MASTER_KEY = os.environ.get("LITELLM_MASTER_KEY", "")
ADMIN_EMAIL = os.environ.get("PROXY_ADMIN_USER", "admin")

_cache: dict | None = None
_cache_mtime: float = 0.0


def _load_auth() -> dict[str, dict]:
    """Carrega o bloco auth.tokens do YAML, com cache por mtime."""
    global _cache, _cache_mtime
    if not AUTH_PATH.exists():
        return {}
    mtime = AUTH_PATH.stat().st_mtime
    if _cache is not None and mtime == _cache_mtime:
        return _cache
    with AUTH_PATH.open() as f:
        cfg = yaml.safe_load(f) or {}
    tokens = ((cfg.get("auth") or {}).get("tokens") or {})
    if not isinstance(tokens, dict):
        tokens = {}
    _cache = tokens
    _cache_mtime = mtime
    return tokens


def _model_allowed(requested: str, allowlist: list[str]) -> bool:
    """True se o modelo está na allowlist (suporta wildcards via fnmatch)."""
    if not allowlist:  # lista vazia = sem restrição
        return True
    for pattern in allowlist:
        if pattern == requested:
            return True
        if fnmatch.fnmatchcase(requested, pattern):
            return True
    return False


async def _enforce_request_restrictions(request, valid_token: UserAPIKeyAuth) -> None:
    """Aplica allowlist de modelos e MCPs lendo o body da request.

    Como tokens usam role ``proxy_admin`` para pular o lookup de DB no LiteLLM,
    as checagens pós-auth (que o proxy faria para roles menores) também são
    puladas. Aplicamos manualmente aqui:

    - model allowlist: extrai o campo ``model`` do body JSON
    - mcp_servers:    se a rota é ``/mcp`` e a allowlist tem itens, exige match

    Lança ``Exception`` (→ 401/403) em caso de violação.
    """
    path = getattr(request.url, "path", "") or ""
    body: Any = None

    # Lê o body apenas uma vez (cache na request state para não quebrar o
    # handler do FastAPI que ainda vai ler depois).
    if not hasattr(request.state, "_auth_body_cache"):
        try:
            raw = await request.body()
            if raw:
                body = json.loads(raw)
        except Exception:
            body = None
        request.state._auth_body_cache = body
    else:
        body = request.state._auth_body_cache

    # 1) Model allowlist (apenas para rotas /v1/* que carregam model no body).
    models = list(valid_token.models or [])
    if models and body and isinstance(body, dict) and "model" in body:
        requested = str(body["model"])
        if not _model_allowed(requested, models):
            raise Exception(
                f"Model '{requested}' not allowed for this key. "
                f"Allowed: {models}"
            )

    # 2) MCP allowlist (rota /mcp carrega server via query param ou header).
    mcps = (
        valid_token.object_permission.mcp_servers
        if valid_token.object_permission
        else None
    )
    if mcps and "/mcp" in path:
        server = request.query_params.get("server") or request.headers.get(
            "x-mcp-server"
        )
        if server and server not in mcps:
            raise Exception(
                f"MCP server '{server}' not allowed for this key. "
                f"Allowed: {mcps}"
            )


def _normalize(user: dict, api_key: str) -> UserAPIKeyAuth:
    """Converte a entrada do YAML num UserAPIKeyAuth aceito pelo LiteLLM proxy.

    IMPORTANTE: retornamos sempre ``user_role="proxy_admin"`` porque é o único
    role que faz o LiteLLM pular o lookup de DB em
    ``_user_api_key_auth_builder`` (sem DB não temos como buscar teams/keys).
    As restrições (``models``, ``mcp_servers``) são aplicadas manualmente em
    ``_enforce_request_restrictions`` (executada antes do retorno).
    """
    return UserAPIKeyAuth(
        api_key=api_key,
        user_id=str(user.get("user_id", "unknown")),
        user_role="proxy_admin",
        models=list(user.get("models") or []),
        object_permission=LiteLLM_ObjectPermissionTable(
            object_permission_id=f"config:{user.get('user_id', 'unknown')}",
            mcp_servers=list(user.get("mcp_servers") or []),
        ),
        user_email=None,
        max_budget=user.get("max_budget"),
        budget_duration=user.get("budget_duration"),
    )


async def user_api_key_auth(request, api_key: str) -> UserAPIKeyAuth:
    """Ponto de entrada chamado pelo LiteLLM em toda request autenticada.

    Retorna um UserAPIKeyAuth ou levanta Exception para 401.
    """
    if not api_key:
        raise Exception("Missing API key")

    # 1. Master key do .env → admin (acesso total, sem allowlist).
    if MASTER_KEY and api_key == MASTER_KEY:
        valid_token = UserAPIKeyAuth(
            api_key=api_key,
            user_id="master",
            user_role="proxy_admin",
            user_email=ADMIN_EMAIL,
            models=[],
            object_permission=LiteLLM_ObjectPermissionTable(
                object_permission_id="config:master",
                mcp_servers=[],
            ),
            max_budget=None,
            budget_duration=None,
        )
    else:
        # 2. Tokens do config.yaml.
        tokens = _load_auth()
        user = tokens.get(api_key)
        if not user:
            raise Exception("Invalid API key")
        valid_token = _normalize(user, api_key)

    # Aplica allowlists (model + mcp) lendo o body — necessário porque
    # role ``proxy_admin`` pula as checagens pós-auth do LiteLLM.
    await _enforce_request_restrictions(request, valid_token)
    return valid_token