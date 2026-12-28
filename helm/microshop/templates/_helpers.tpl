{{- define "microshop.image" -}}
{{ required "image.registry is required" .root.Values.image.registry }}/microshop-{{ .name }}:{{ required "image.tag is required" .root.Values.image.tag }}
{{- end }}

{{- define "microshop.containerSecurity" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: [ALL]
{{- end }}
