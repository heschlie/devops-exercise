# PersonsFinder

A Spring Boot REST API for finding people by geographic proximity.

## Project structure

```
.
├── src/                    # Kotlin application source
├── k8s/                    # Production Kubernetes manifests (EKS)
├── minikube/               # Local Kubernetes manifests (minikube)
├── .github/workflows/      # CI/CD GitHub Actions workflows
├── Dockerfile              # Multi-stage container build
└── build.gradle.kts        # Gradle build configuration
```

## CI/CD workflows

| Workflow | Trigger | What it does |
|---|---|---|
| `pull-request.yaml` | Pull request to `main` | Lint, test, Snyk scans (code, container, IaC) |
| `merge.yaml` | Push to `main` | Build image, push to non-prod ECR tagged with git short SHA |
| `tag.yaml` | Push of a `v*` tag | Promote the SHA-tagged image from non-prod ECR to production ECR, tagged with the git tag |

---

## Local development with minikube

### Prerequisites

- [Docker](https://docs.docker.com/get-docker/)
- [minikube](https://minikube.sigs.k8s.io/docs/start/) v1.30+
- [kubectl](https://kubernetes.io/docs/tasks/tools/)
- JDK 11

### 1. Start minikube

```bash
minikube start
```

### 2. Enable required addons

The **ingress** addon provides the NGINX Ingress Controller for local HTTP
routing. The **metrics-server** addon is required for the HPA to read CPU
metrics and perform autoscaling.

```bash
minikube addons enable ingress
minikube addons enable metrics-server
```

Verify both are running before proceeding:

```bash
kubectl -n ingress-nginx get pods
kubectl -n kube-system get pods -l k8s-app=metrics-server
```

### 3. Build the application image inside minikube

Point your shell's Docker CLI at minikube's internal Docker daemon. Images
built this way are immediately available to the cluster without pushing to
any registry.

```bash
eval $(minikube docker-env)
```

> **Note:** this export is scoped to the current terminal session. Run it
> again in any new terminal before building or the image will be built in
> your host Docker daemon and will not be visible to minikube.

Build the container image:

```bash
docker build -t personfinder:dev .
```

Confirm the image is visible inside minikube:

```bash
minikube image ls | grep personfinder
```

### 4. Deploy to minikube

Apply the namespace first so it exists before the secret is created:

```bash
kubectl apply -f minikube/namespace.yaml
```

Create the application secret imperatively. This keeps credentials out of
version control entirely — do not create a `secret.yaml` file for this:

```bash
kubectl -n personfinder create secret generic personfinder-secrets \
  --from-literal=OPEN_API_KEY=your-key-here
```

Apply the remaining manifests:

```bash
kubectl apply -f minikube/
```

Watch the pod come up (Spring Boot with JPA typically takes 30–60 s):

```bash
kubectl -n personfinder get pods -w
```

Once the pod shows `Running` and `1/1` ready, the startup probe has passed
and the application is serving traffic.

### 5. Configure local DNS

The ingress routes traffic for the hostname `waldo.local`. Add it to your
hosts file pointing at the minikube node IP:

```bash
echo "$(minikube ip) waldo.local" | sudo tee -a /etc/hosts
```

> **macOS with the Docker driver:** `minikube ip` may return an unreachable
> IP. If `curl http://waldo.local` times out, run `minikube tunnel` in a
> separate terminal (it requires sudo) and use `127.0.0.1 waldo.local`
> in your hosts file instead.

### 6. Verify the application

```bash
curl -I http://waldo.local/api/v1/persons
```

A `HTTP/1.1 200` response confirms the ingress, service, and pod are all wired up
correctly.

### Updating the image after a code change

Because `imagePullPolicy: Never` is set, Kubernetes will not re-pull the
image automatically. After rebuilding you must restart the deployment to
pick up the new image:

```bash
eval $(minikube docker-env)
docker build -t personfinder:dev .
kubectl -n personfinder rollout restart deployment/personfinder
```

### Testing the HPA locally

The HPA requires the metrics-server addon (enabled in step 2) and a short
warm-up period after the pod starts before metrics are available.

Check the current HPA state:

```bash
kubectl -n personfinder get hpa personfinder
```

You can generate load to trigger scale-out using the `busybox` pod approach:

```bash
kubectl run load --image=busybox --restart=Never -it --rm -- \
  /bin/sh -c "while true; do wget -q -O- http://personfinder.personfinder.svc.cluster.local/api/v1/persons; done"
```

Watch the HPA react in a separate terminal:

```bash
kubectl -n personfinder get hpa personfinder -w
```

### Updating the secret

To rotate or change the `OPEN_API_KEY` value after the initial deploy:

```bash
kubectl -n personfinder create secret generic personfinder-secrets \
  --from-literal=OPEN_API_KEY=your-new-key \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n personfinder rollout restart deployment/personfinder
```

### Teardown

Remove all deployed resources:

```bash
kubectl delete -f minikube/
```

Remove the hosts entry:

```bash
sudo sed -i '' '/waldo\.local/d' /etc/hosts          # macOS
sudo sed -i '/waldo\.local/d' /etc/hosts              # Linux
```

Stop minikube (preserves cluster state):

```bash
minikube stop
```

Delete the cluster entirely:

```bash
minikube delete
```

---

## Production deployment (EKS)

The `k8s/` manifests target an EKS cluster and depend on the following
cluster-level components being installed:

| Component | Purpose |
|---|---|
| External Secrets Operator | Syncs secrets from AWS Secrets Manager |
| Traefik Ingress Controller | In-cluster TLS termination |
| cert-manager | Provisions and renews Let's Encrypt certificates |
| external-dns | Creates Route 53 records from Ingress hostnames |
| metrics-server | Provides CPU metrics to the HPA |

Before applying, replace the following placeholders in the manifests:

| Placeholder | File | Value |
|---|---|---|
| `<AWS_ACCOUNT_ID>` | `k8s/serviceaccount.yaml`, `k8s/deployment.yaml` | Your AWS account ID |
| `<GITHUB_ACTIONS_ROLE_ARN>` | `.github/workflows/merge.yaml` | IAM role ARN for the merge workflow |
| `<SOURCE_GITHUB_ACTIONS_ROLE_ARN>` | `.github/workflows/tag.yaml` | IAM role ARN for reading non-prod ECR |
| `<PROD_GITHUB_ACTIONS_ROLE_ARN>` | `.github/workflows/tag.yaml` | IAM role ARN for pushing to prod ECR |
| `waldo.example.com` | `k8s/ingress.yaml` | Your real domain |

Apply:

```bash
kubectl apply -f k8s/namespace.yaml
kubectl apply -f k8s/
```
