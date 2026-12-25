# 用 layers.json 统一改写所有 geomap 面板（含折叠行内的面板）：
#   - 底图替换为 .basemap
#   - .layers 中的图层插入到面板原有数据图层之前（同名图层先去重，可重复执行）
$m[0] as $cfg
| ($cfg.layers | map(.name)) as $names
| walk(
    if type == "object" and .type == "geomap" and has("options") then
      .options.basemap = $cfg.basemap
      | .options.layers = ($cfg.layers + ((.options.layers // []) | map(select(.name as $n | $names | index($n) | not))))
    else . end
  )
