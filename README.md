# Deploy and Host Conductor on Railway

[![Deploy on Railway](https://railway.com/button.svg)](https://railway.com/deploy/conductor-server?referralCode=sLjDXb&utm_medium=integration&utm_source=button&utm_campaign=conductor)

[Conductor](https://github.com/conductor-oss/conductor) is the open-source durable workflow and AI agent orchestration engine created at Netflix: define workflows as JSON (or in code with the Python, Java, Go, JavaScript and C# SDKs), and Conductor runs every step, retries what fails, waits days for a person or a signal without holding a thread, and resumes after any crash or deploy from the last completed step. This template runs Conductor OSS from the official image, UI included, on its own Postgres, with a login in front of everything.

## About Hosting Conductor

- **A login in front.** Conductor OSS has no authentication: anyone who can reach it can start, change or delete workflows. Here the public domain is guarded by a password (HTTP basic auth) covering the UI, the REST API, Swagger and the metrics; only `/healthz` answers without it. The user is `CONDUCTOR_USER`, the password a generated `CONDUCTOR_PASSWORD`. Requests another website triggers from a signed-in browser are refused.
- **Two services, nothing else.** **Conductor** (the server and the UI) and **Postgres**, which holds the workflow state, the task queues, the search index behind the Executions page and large payloads. No Elasticsearch, no Redis.
- **Workers inside the project skip the login.** A worker running as another service in the same Railway project talks to `http://conductor.railway.internal:8080/api` over the private network.
- **Durable.** Workflow definitions, running and finished executions and queued tasks live in Postgres; uploaded task files on a volume. Redeploys and restarts resume work where it stopped.
- **A clear page instead of a crash loop.** A short password, a malformed `DATABASE_URL`, a database that refuses the password or too little memory gives a page saying what to fix, and the deploy stays up.

## Common Use Cases

- Orchestrating microservices: order fulfilment, payments, onboarding flows with retries, timeouts and compensation
- Durable AI agents and LLM pipelines (built-in LLM, MCP and A2A tasks) that survive crashes and long waits
- Human-in-the-loop approvals and processes that wait days for a signal
- Scheduled and event-driven jobs with a UI to inspect, retry, rerun or terminate every run

## Dependencies for Conductor Hosting

- Postgres (included)

### Deployment Dependencies

- [Conductor on GitHub](https://github.com/conductor-oss/conductor)
- [Conductor documentation](https://docs.conductor-oss.org/)
- [Template source on GitHub](https://github.com/two-workspaces/conductor)

### Implementation Details

**Sign in.** Wait for the first deploy (the first boot creates the tables, about two minutes), open the Conductor service's domain and log in with `CONDUCTOR_USER` and `CONDUCTOR_PASSWORD` from its **Variables** tab. To change the password, edit the variable and redeploy.

**Call the API from outside.** Every request needs the same login, e.g.
`curl -u admin:PASSWORD https://YOUR-DOMAIN/api/metadata/workflow`. Conductor's SDKs accept a server URL; put the login in it (`https://admin:PASSWORD@YOUR-DOMAIN/api`) or add an `Authorization: Basic …` header, depending on the SDK.

**Workers in the same project.** Point them at `http://conductor.railway.internal:8080/api` (use the Conductor service's name if you renamed it). Port 8080 is the server itself, without the login: it is not on the public domain and only services inside this project and environment can reach it. Don't add a public domain or TCP proxy for port 8080. Metrics for Prometheus are at `/actuator/prometheus` on either port. The gRPC API is off; workers use HTTP.

**Try it.** Register a task and a workflow, start it, then act as the worker:

```
curl -u admin:PASSWORD -H 'Content-Type: application/json' https://YOUR-DOMAIN/api/metadata/taskdefs -d '[{"name":"greet","retryCount":1,"timeoutSeconds":300,"responseTimeoutSeconds":60}]'
curl -u admin:PASSWORD -H 'Content-Type: application/json' https://YOUR-DOMAIN/api/metadata/workflow -d '{"name":"hello","version":1,"schemaVersion":2,"tasks":[{"name":"greet","taskReferenceName":"greet","type":"SIMPLE","inputParameters":{"who":"${workflow.input.who}"}}]}'
curl -u admin:PASSWORD -H 'Content-Type: application/json' https://YOUR-DOMAIN/api/workflow/hello -d '{"who":"Railway"}'
curl -u admin:PASSWORD 'https://YOUR-DOMAIN/api/tasks/poll/greet?workerid=me'
curl -u admin:PASSWORD -H 'Content-Type: application/json' https://YOUR-DOMAIN/api/tasks -d '{"workflowInstanceId":"WORKFLOW_ID","taskId":"TASK_ID","status":"COMPLETED","outputData":{"msg":"hi"}}'
```

**Scripts.** INLINE tasks run JavaScript in GraalJS with host access restricted: scripts see their inputs but can't call Java methods on them, which would otherwise let a workflow author run anything inside the container. Upstream makes this the default from 3.35.

**LLM tasks.** Set `OPENAI_API_KEY` or `ANTHROPIC_API_KEY` (others: `GEMINI_API_KEY`, `MISTRAL_API_KEY`, `AZURE_OPENAI_API_KEY`…, see Conductor's docs) on the Conductor service to use the built-in LLM tasks.

**Memory.** Measured on Railway: the Conductor service sits at about 0.35-0.45 GB and Postgres at 0.1-0.4 GB (most of that is cache the kernel gives back), so the pair needs roughly 0.5-0.8 GB. Both fit the 0.5 GB per-service limit of the Free plan: a first boot on an empty database and 3,000 workflow round trips, 16 at a time, ran at 0.5 GB with no restarts. The Java heap follows the service's memory limit (160 MB at 0.5 GB, 476 MB at 1 GB, at most 1 GB), and under 1 GB only the quick JIT tier runs to save native memory. Below 400 MB the service shows a page asking for more instead of starting. `CONDUCTOR_HEAP_MB` sets the heap yourself, `JAVA_OPTS` replaces all JVM options, `DB_POOL_SIZE` (default 10) sizes the connection pool. Give the service 1 GB or more for big payloads or many concurrent workflows.

**Upgrades.** The image is pinned to a Conductor release; the template repo moves it forward and Conductor migrates the Postgres schema on boot.

## Why Deploy Conductor on Railway?

Railway is a singular platform to deploy your infrastructure stack. Railway will host your infrastructure so you don't have to deal with configuration, while allowing you to vertically and horizontally scale it.

By deploying Conductor on Railway, you are one step closer to supporting a complete full-stack application with minimal burden. Host your servers, databases, AI agents, and more on Railway.

---

This template is a community deployment of the official Conductor OSS image (Apache-2.0) and is not endorsed by or affiliated with Netflix or Orkes.
