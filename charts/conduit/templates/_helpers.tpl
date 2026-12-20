{{- define "conduit.labels" -}}
app.kubernetes.io/part-of: conduit
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
environment: {{ .Values.environment | quote }}
{{- end }}

{{/* Selector labels. Usage: include "conduit.selector" (dict "root" . "component" "api") */}}
{{- define "conduit.selector" -}}
app.kubernetes.io/name: conduit-{{ .component }}
app.kubernetes.io/instance: {{ .root.Release.Name }}
{{- end }}

{{/* Image reference. Usage: include "conduit.image" (dict "root" . "image" .Values.api.image) */}}
{{- define "conduit.image" -}}
{{- $registry := required "imageRegistry is required (set by the ApplicationSet)" .root.Values.imageRegistry -}}
{{- $tag := required (printf "%s image tag is required (set by CI)" .image.repository) .image.tag -}}
{{ printf "%s/%s:%s" $registry .image.repository $tag }}
{{- end }}

{{- define "conduit.podSecurityContext" -}}
runAsNonRoot: true
runAsUser: {{ .uid }}
runAsGroup: {{ .uid }}
fsGroup: {{ .uid }}
seccompProfile:
  type: RuntimeDefault
{{- end }}

{{- define "conduit.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: ["ALL"]
{{- end }}

{{/* Spread replicas across zones first, then nodes. */}}
{{- define "conduit.topologySpread" -}}
- maxSkew: 1
  topologyKey: topology.kubernetes.io/zone
  whenUnsatisfiable: ScheduleAnyway
  labelSelector:
    matchLabels:
      {{- include "conduit.selector" . | nindent 6 }}
- maxSkew: 1
  topologyKey: kubernetes.io/hostname
  whenUnsatisfiable: ScheduleAnyway
  labelSelector:
    matchLabels:
      {{- include "conduit.selector" . | nindent 6 }}
{{- end }}
