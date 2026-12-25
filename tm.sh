#!/usr/bin/env bash
# teslamate_cn 维护工具：官方引用目录 teslamate/（git submodule，固定在某个 release tag）+ patches/
set -euo pipefail
cd "$(dirname "$0")"
SUB=teslamate
URL="${UPSTREAM_URL:-https://github.com/teslamate-org/teslamate.git}"
PATCHSET="$(tr -d '[:space:]' < PATCHSET)"
GIT_ID=(-c user.name=teslamate_cn -c user.email=teslamate_cn@users.noreply.github.com)

die(){ echo "!! $*" >&2; exit 1; }
sub(){ git -C "$SUB" "$@"; }
pinned(){ git ls-files -s "$SUB" | awk '{print $2}'; }            # 主仓库记录的引用 commit
latest(){
  git ls-remote --tags --refs "$URL" 'v*' | awk -F/ '{print $3}' \
    | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -n1
}
ref(){                                                            # 引用 commit 对应的官方 tag
  local sha; sha="$(pinned)"; [[ -n "$sha" ]] || die "尚未初始化引用目录，请先 ./tm.sh sync latest"
  git ls-remote --tags "$URL" | awk -v s="$sha" '$1==s{sub("refs/tags/","",$2); sub(/\^\{\}$/,"",$2); print $2}' \
    | grep -E '^v[0-9]' | sort -V | tail -n1 | grep . || die "引用 $sha 不是官方 release tag"
}
in_am(){ [[ -d "$(sub rev-parse --git-path rebase-apply)" ]]; }

cmd_sync(){                                                       # 更新引用目录到指定 tag
  local tag="${1:-latest}"; [[ "$tag" == latest ]] && tag="$(latest)"
  if [[ -z "$(pinned)" ]]; then
    git submodule add "$URL" "$SUB" >/dev/null 2>&1 || git submodule update --init "$SUB"
  else
    git submodule update --init "$SUB" >/dev/null
  fi
  in_am && sub am --abort
  local depth=(); [[ -f "$(sub rev-parse --git-dir)/shallow" ]] && depth=(--depth=1)
  sub fetch -q "${depth[@]}" origin "+refs/tags/$tag:refs/tags/$tag"
  sub -c advice.detachedHead=false checkout -q --detach "refs/tags/$tag"
  git add "$SUB"
  echo ">> 引用目录 $SUB → $tag（已暂存，记得提交）"
}

cmd_apply(){                                                      # 在引用目录建 cn 分支并按序应用补丁
  local base; base="$(pinned)"
  in_am && sub am --abort
  sub checkout -q -B cn "$base"
  shopt -s nullglob; local p=(patches/*.patch)
  (( ${#p[@]} )) || { echo ">> 无补丁"; return; }
  if ! sub "${GIT_ID[@]}" am -q --3way "${p[@]/#/$PWD/}"; then
    cat >&2 <<MSG
!! 补丁冲突：$(sub am --show-current-patch=raw 2>/dev/null | sed -n 's/^Subject: //p' | head -1)
   在 $SUB/ 中解决冲突 → git add <文件> → ./tm.sh continue
MSG
    exit 1
  fi
  echo ">> 已在 $SUB 分支 cn 应用 ${#p[@]} 个补丁（基于 $(ref)）"
}

cmd_continue(){ sub "${GIT_ID[@]}" am --continue && echo ">> 全部补丁已应用"; }

cmd_export(){                                                     # cn 分支提交 → patches/，引用目录复位
  in_am && die "补丁尚未应用完成，请先 ./tm.sh continue"
  [[ -z "$(sub status --porcelain)" ]] || die "$SUB 有未提交改动，请先在 cn 分支 commit"
  local base; base="$(pinned)"
  rm -f patches/*.patch
  sub format-patch -q "$base..cn" -o "$PWD/patches" -N --zero-commit --no-signature --no-stat
  sub -c advice.detachedHead=false checkout -q --detach "$base"
  git add -A patches "$SUB"
  echo ">> 已导出 $(ls patches/*.patch | wc -l) 个补丁；继续开发: git -C $SUB checkout cn"
  echo ">> 发布前请递增 PATCHSET（当前 $PATCHSET），然后 commit & push"
}

cmd_map(){                                                        # 构建前：按 grafana-map/ 改写地图面板（提交到 cn-build 分支）
  command -v jq >/dev/null || die "需要 jq"
  sub rev-parse -q --verify cn >/dev/null || die "请先 ./tm.sh apply"
  [[ -z "$(sub status --porcelain)" ]] || die "$SUB 有未提交改动，请先在 cn 分支 commit"
  sub checkout -q -B cn-build cn
  local n=0 c f
  while IFS= read -r -d '' f; do
    jq --slurpfile m grafana-map/layers.json -f grafana-map/apply.jq "$f" > "$f.tmp" && mv "$f.tmp" "$f"
    c=$(jq --arg t geomap '[..|objects|select(.type==$t)]|length' "$f"); n=$((n+c))
  done < <(find "$SUB/grafana/dashboards" -name '*.json' -print0)
  (( n > 0 )) || die "未找到任何 geomap 面板，请检查官方仪表盘结构"
  cp grafana-map/cn-entrypoint.sh "$SUB/grafana/cn-entrypoint.sh"
  cat grafana-map/Dockerfile.append >> "$SUB/grafana/Dockerfile"
  sub add -A grafana
  sub "${GIT_ID[@]}" commit -q -m "cn-build: grafana map layers"
  echo ">> 已改写 $n 个地图面板（$SUB 分支 cn-build）"
}

cmd_build(){                                                      # 本地构建验证（cn 分支 + 地图改写）
  local v; v="$(ref)-$PATCHSET-local"
  cmd_map
  trap 'sub checkout -q cn' EXIT
  docker build -t "teslamate_cn:$v" "$SUB"
  docker build -t "teslamate_cn/grafana:$v" -f "$SUB/grafana/Dockerfile" "$SUB"
  echo ">> 本地镜像 teslamate_cn:$v / teslamate_cn/grafana:$v（grafana 运行时需设置 TIANDITU_TK）"
}

cmd_status(){
  echo "引用: $(ref)   官方最新: $(latest)   补丁集: $PATCHSET   补丁: $(ls patches/*.patch 2>/dev/null | wc -l)"
  echo "$SUB 当前: $(sub rev-parse --abbrev-ref HEAD 2>/dev/null)$(in_am && echo '（补丁应用中）' || true)"
}

case "${1:-help}" in
  sync)     cmd_sync "${2:-latest}" ;;
  apply)    cmd_apply ;;
  continue) cmd_continue ;;
  export)   cmd_export ;;
  map)      cmd_map ;;
  build)    cmd_build ;;
  status)   cmd_status ;;
  ref)      ref ;;
  latest)   latest ;;
  version)  echo "$(ref)-$PATCHSET" ;;
  *) cat <<'H'
用法: ./tm.sh <命令>
  sync [tag|latest]  更新引用目录 teslamate/ 到指定官方 tag（默认最新 release）
  apply              在 teslamate/ 建 cn 分支并应用 patches/
  continue           解决冲突后继续应用补丁
  map                构建前改写 grafana 地图面板（CI 使用；build 会自动调用）
  build              本地构建镜像验证（需 commit 后执行）
  export             把 cn 分支提交导出为 patches/，引用目录复位到 tag
  status | ref | latest | version
H
  ;;
esac
