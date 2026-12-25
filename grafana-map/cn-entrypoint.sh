#!/bin/sh
# teslamate_cn：每次启动从模板恢复仪表盘，并把地图 key 占位符替换为环境变量 TIANDITU_TK
TPL=/usr/share/teslamate_cn
for d in dashboards dashboards_internal dashboards_reports; do
  [ -d "$TPL/$d" ] && cp -f "$TPL/$d"/*.json "/$d/" 2>/dev/null
done
if [ -n "$TIANDITU_TK" ]; then
  tk=$(printf '%s' "$TIANDITU_TK" | sed 's/[&|\\]/\\&/g')
  find /dashboards /dashboards_internal /dashboards_reports -name '*.json' \
    -exec sed -i "s|__TIANDITU_TK__|$tk|g" {} + 2>/dev/null
else
  echo "[teslamate_cn] WARN: 未设置环境变量 TIANDITU_TK，天地图瓦片将无法加载" >&2
fi
exec /run.sh "$@"
