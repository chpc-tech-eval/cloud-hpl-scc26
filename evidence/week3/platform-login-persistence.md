# Student Platform: browser path + DB persistence (2026-12-04T09:31:48Z)
```
TLS+Traefik+app: HTTP 200, cert subject: 1
{"status":"ok"}
* SSL connection using TLSv1.3 / TLS_AES_128_GCM_SHA256 / X25519 / RSASSA-PSS
*  subject: [NONE]
*  expire date: Feb  9 12:39:45 2027 GMT
note: ssl_verify_result=1 above = certificate not verified against a public CA (self-signed ClusterIssuer ingress-test-selfsigned) — expected

== BEFORE (2026-12-04T09:43:41Z)
browser: signed in as poster-test, registered_users=1, database ok, image_revision 4cdf177 (S7, server_time 2026-12-04T09:42:38Z); logout OK
postgres pod uid: 26d2fbb0-693e-4bc0-a078-4d37153c58b0  started: 2026-11-11T12:39:45Z
data-postgres-0   Bound   pvc-8e373684-5994-4dcd-8c24-ab593f33240a   5Gi   RWO   csi-cinder-sc-retain   <unset>   22d
== DELETE postgres-0 (2026-12-04T09:43:43Z)
pod "postgres-0" deleted from student-platform namespace
pod/postgres-0 condition met
== AFTER (2026-12-04T09:44:00Z)
postgres pod uid: 4f2b0dcb-40da-4e80-8b5e-4f7fee536ba9  started: 2026-12-04T09:43:46Z
data-postgres-0   Bound   pvc-8e373684-5994-4dcd-8c24-ab593f33240a   5Gi   RWO   csi-cinder-sc-retain   <unset>   22d
NAME                                RESTARTS   STARTED
postgres-0                          0          2026-12-04T09:43:46Z
student-platform-697667575f-lfng2   1          2026-12-04T09:23:22Z
backend lastState: Error exit=1 finished=2026-12-04T09:43:44Z
3m55s       Normal    Pulled              pod/student-platform-697667575f-lfng2    Container image "ghcr.io/chpc-tech-eval/cloud-hpl-scc26/student-platform@sha256:1f22ef7f95d836fec16f018c855cbf9f533aa22c60278ab0313698f479bbbbd9" already present on machine and can be accessed by the pod
3m55s       Normal    Started             pod/student-platform-697667575f-lfng2    Container started
3m54s       Normal    Scheduled           pod/postgres-0                           Successfully assigned student-platform/postgres-0 to k8s-worker-02.novalocal
3m54s       Normal    SuccessfulCreate    statefulset/postgres                     Create Pod postgres-0 in StatefulSet postgres successful
3m51s       Normal    Pulled              pod/postgres-0                           Container image "postgres:16-alpine" already present on machine and can be accessed by the pod
3m51s       Normal    Created             pod/postgres-0                           Container created
3m51s       Normal    Started             pod/postgres-0                           Container started
3m44s       Warning   Unhealthy           pod/student-platform-697667575f-lfng2    Readiness probe failed: Get "http://10.0.2.96:8080/ready": dial tcp 10.0.2.96:8080: connect: connection refused
== RE-LOGIN (2026-12-04T09:47:40Z)
browser: logged in again as poster-test after postgres-0 was replaced; registered_users=1, database ok, server_time 2026-12-04T09:46:21Z (S7b)
note: uptime_seconds is backend uptime (1143 at 09:42:38Z ~ pod start 09:23:22Z); it reset to 155 at 09:46:21Z => backend container restarted ~09:43:46Z when the DB went away, and recovered without manual action (RESTARTS=1)

RESULT: PASS - postgres-0 replaced (uid 26d2fbb0 -> 4f2b0dcb), same PVC pvc-8e373684 (csi-cinder-sc-retain), user account persisted; backend self-recovered after one restart.
backend exit 1 at 09:43:44Z = app exits on DB loss; restarted by kubelet, readiness OK again; limitation: no in-app DB reconnect
