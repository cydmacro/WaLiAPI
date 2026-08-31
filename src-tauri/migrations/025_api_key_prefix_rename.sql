-- 存量 API 密钥前缀迁移：sk-waliapi-<uuid> → sk-gateway-<uuid>
-- 仅替换前缀，保留 uuid 部分，因此密钥的唯一性与关联记录（request_logs 等）不受影响。
-- 'sk-waliapi-' 长度为 11，substr(key, 12) 取其后的 uuid。
UPDATE api_keys
SET key = 'sk-gateway-' || substr(key, 12)
WHERE key LIKE 'sk-waliapi-%';
