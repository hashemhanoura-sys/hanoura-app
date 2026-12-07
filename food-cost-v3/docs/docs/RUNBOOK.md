
# Hanoura Kitchen Pro – Food Cost V3
## Operations Runbook

### 1. Purpose
This document describes the safe testing and maintenance procedure for Food Cost V3.

### 2. Current Status
- Food Cost V3 automated tests: Passed.
- PostgreSQL functional tests: Passed.
- Security and tenant isolation tests: Passed.
- Concurrency tests: Passed.
- Production deployment: Not yet approved.
- Application integration: Pending review.

### 3. Repository
- Repository: hashemhanoura-sys/hanoura-app
- Feature branch: Feature/food-cost-v3
- Production branch: main
- Cloudflare Worker: hanoura-kitche

### 4. Main Files
- fc-schema-v3-final.sql
- costing-engine.js
- tests.js
- README.md
- tests/

### 5. Test Execution
Run the automated GitHub Actions workflow:
Hanoura Food Cost V3 Tests.

The PostgreSQL test suite is executed through:
bash food-cost-v3/tests/run_all.sh

JavaScript tests are executed through:
node tests.js

### 6. Safety Rules
- Never execute the V3 schema against production without a separately approved migration plan.
- Never modify or delete V2 files as part of V3 testing.
- Do not merge into main before application integration review.
- Keep tenant isolation and role permissions intact.
- Do not expose database service credentials in client-side code.

### 7. Deployment
Deployment to Cloudflare Workers is pending integration review and approval.

### 8. Completion Criteria
- All automated tests pass.
- Database migration is reviewed and approved.
- Application API integration is verified.
- Authentication and kitchen-level authorization are verified.
- Cloudflare deployment is tested without affecting existing production data.
