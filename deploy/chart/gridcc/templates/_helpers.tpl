{{- define "gridcc.image" -}}{{ .Values.image.repository }}:{{ .Values.image.tag }}{{- end -}}

{{- define "gridcc.labels" -}}
app.kubernetes.io/part-of: gridcc
app.kubernetes.io/version: {{ .Values.image.tag | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{/* pod-level security context */}}
{{- define "gridcc.podSecurity" -}}
{{- if .Values.hardening.enabled }}
securityContext:
  runAsNonRoot: true
  runAsUser: {{ .uid | default 10001 }}
  runAsGroup: {{ .uid | default 10001 }}
  fsGroup: {{ .uid | default 10001 }}
  seccompProfile: {type: RuntimeDefault}
automountServiceAccountToken: false
{{- end }}
{{- end -}}

{{/* container-level security context */}}
{{- define "gridcc.containerSecurity" -}}
{{- if .Values.hardening.enabled }}
securityContext:
  allowPrivilegeEscalation: false
  readOnlyRootFilesystem: true
  capabilities: {drop: [ALL]}
{{- end }}
{{- end -}}

{{- define "gridcc.fastEviction" -}}
tolerations:
  - {key: node.kubernetes.io/unreachable, operator: Exists, effect: NoExecute, tolerationSeconds: 10}
  - {key: node.kubernetes.io/not-ready, operator: Exists, effect: NoExecute, tolerationSeconds: 10}
{{- end -}}

{{- define "gridcc.dbEnv" -}}
{{- if .Values.tls.enabled }}
- {name: DB_SSL_DIR, value: /etc/ccl/db-tls}
- {name: DB_USER, value: {{ .dbUser | default "scada" }}}
{{- else }}
- {name: DB_PASSWORD, valueFrom: {secretKeyRef: {name: historian-auth, key: password}}}
{{- end }}
{{- end -}}

{{/* TLS volume: the cert-manager secret, optionally with ca.crt replaced by the site trust bundle */}}
{{- define "gridcc.tlsVolume" -}}
{{- if .root.Values.tls.trustBundle }}
- name: {{ .name }}
  projected:
    defaultMode: 0440
    sources:
      - secret: {name: {{ .secret }}, items: [{key: tls.crt, path: tls.crt}, {key: tls.key, path: tls.key}]}
      - configMap: {name: ccl-trust-bundle, items: [{key: ca-bundle.crt, path: ca.crt}]}
{{- else }}
- {name: {{ .name }}, secret: {secretName: {{ .secret }}, defaultMode: 0440}}
{{- end }}
{{- end -}}
