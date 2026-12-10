{{/*
An image reference from parts (added in 1.3.0). Call with a dict:
  {{ include "platform-lib.image" (dict "registry" "r.example.com" "repository" "team/app" "tag" "1.0") }}
*/}}
{{- define "platform-lib.image" -}}
{{- $registry := required "platform-lib.image: registry is required" .registry -}}
{{- $repo := required "platform-lib.image: repository is required" .repository -}}
{{- $tag := required "platform-lib.image: tag is required" .tag -}}
{{- printf "%s/%s:%s" (trimSuffix "/" $registry) $repo $tag -}}
{{- end }}
