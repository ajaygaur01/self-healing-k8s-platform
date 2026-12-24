# Break-and-Fix Log

## Day 8 Canary Rollback Drill

- Bad revision: `bf9b9ca` set `ERROR_RATE` to `0.5` in the Todo API Rollout PodTemplate.
- Rollout: `todo-api`; stable ReplicaSet hash `6b587f4784`; bad canary hash `598cf6f945`.
- Traffic: 120 one-per-second `GET /todos` requests produced mixed HTTP 200 and HTTP 500 responses while the canary was active. After abort, requests returned HTTP 200 from the stable pods.
- First analysis at 20% completed successfully with three measurements of `[1]` before the sustained traffic was visible in the Prometheus rate window.
- AnalysisRun `todo-api-598cf6f945-2-5` failed at the 50% canary step. Its success-rate measurements were `[0.788638350610547]` at `2026-12-24T18:56:42Z` and `[0.7291666666666666]` at `2026-12-24T18:57:02Z`.
- Rollouts aborted revision 2 because 2 failed measurements exceeded `failureLimit: 1`, scaled ReplicaSet `todo-api-598cf6f945` to 0, and restored stable ReplicaSet `todo-api-6b587f4784` to 2 replicas.
- Recovery: revert commit `24d0e08` restored `ERROR_RATE: "0.0"`; Argo CD returned to `Synced/Healthy`, both stable pods were ready, and `/todos` returned HTTP 200.