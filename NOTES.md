This is just some notes I took before, during, and after the exercise to help follow my logic on how I came to certain answers.

# Planning

## Initial investigations

My initial approach to any new project is to first get generally familiar with the main entry points of the code, understand the build and test processes, and after my initial impressions I like to have Claude give the code base a once over and describe it to me to compare to my own notes.

## Dockerfile

This is a pretty standard process, we'll want to ensure we use a multi-stage build to keep down on container size, use a non-root user for the final image, see if we can use a distroless or similar base for the final image, and ensure we can launch the application reliably ideally via the `ENTRYPOINT` but if needed using the `COMMAND` syntax.

We will want to ensure this process is easily reproducible, and we may want to consider building multi-arch images (I'm not super familiar with kotlin build pipelines so this might be a "in the future" thing) that can be easily performed by our CICD pipeline later.

## Infra

### Cluster

While tempting to spin up an EKS or GKE cluster with all the fixings we will likely stick to local cluster to expedite things. If we do launch a managed cluster we will need to ensure some additional applications are available like External Secrets Operator to pull in secrets from our cloud, Cert-Manager for automating certificate issuance, Admission controller to ensure things like CPU/Memory requests and limits are set. For a local cluster we will simplify and probably need to do some hand wavy things.

## Secrets

My option for this would highly depend on where things are run. At some point you will require a manual step to populate the secret. A few options I like.

- If operating in a managed cloud (AWS/GCP) use a combination of terraform to create the secret with a dummy value, this helps track the secret in IaC and make sure it is managed correctly. Then populate the secret with the key. Pull the secret into the cluster with ESO so it can be referenced as a normal k8s secret by the manifest. This keeps things simple on the implementation side, while tracking used secrets in IaC.
- Store an encrypted version of the secret in the repo via a tool like SOPS. This is a convenient method that works "anywhere" as long as you can control access to the encryption key. You can then use a GitOps deployment model with fluxCD or ArgoCD which both support decrypting the secret before applying it to the cluster. This requires some diligence to ensure one does not accidentally commit the values in plain text and does present some minor risk if the code is leaked, though a sufficiently secure encryption should prevent any risk.
- Use a self-managed service like Vault. This can be used similar to the cloud managed secrets via ESO, but also could be used with the Vault CSI driver to skip k8s secrets entirely if your threat model determines that is needed (more on that later)
- Pull secrets directly in the application via cloud SDK. This is probably the most secure method, though technically if someone gets on the pod/node they can still find a way to assume the role and pull the secret, but it only keeps the secret decrypted in memory. This is overhead on the developers, and is harder to manage at scale, and requires a service with an available SDK or in house created library to do.
- Manually create k8s secrets. This is my least favorite, it can be done on small scale, but it lacks easy tracking, and is infrastructure that is essentially undocumented as there won't be any committed code for it.

There is still discussion out there about using Kubernetes secrets at all. At first glance there seems to be some merit to them, they are only encoded in base64, and stored in the etcd cluster. This can be made better by encrypting the data at rest, but if someone has already gained access to an etcd node, it is going to have access to the keys to decrypt the data unless you are setting a passphrase to unlock the data which would make scaling and maintenance a nightmare.

Essentially it comes down to trying to decide what threat model you are compensating for, in most cases people present it would be a scenario that you have already lost. Think an attacker gaining access to a node, or a pod, or worse someone leaks a kubeconfig and they gain access to a whole cluster. In any of these scenarios you will likely have much larger problems on your hand as they can dump memory, look at disks, etc... In most scenarios these risks are naturally reduced through proper hardening of your cluster by things like no external access to the cluster API, no user logins to the nodes, restrict pods from having a shell when you can  (e.g. using distroless images) and use the newer sidecar debugging when you need to do local debugging on a pod.

That got a bit ranty, but if you want more details there is a good blog post [here](https://www.macchaffee.com/blog/2022/k8s-secrets/) that dives a bit deeper.

### K8s Manifests

This is fairly straight forward if we have followed some of the notes above, there are some things we want to watch out for like we're properly mounting secrets, we're enforcing non-root users as mentioned, requests are set, limits are set for memory and depending on they type of workload CPU is as well, we have sensible liveness and readiness probes. Scaling could start with a simple CPU check with the HPA, but long term something like KEDA might be better if we are tracking thinks like pressure in a queue, number of concurrent users, or some other metric that better represents our current load.

Apologies for another small rant here. CPU limits in k8s should be used with caution, CPU resources aren't like memory or storage in how they are used. In the most general sense if you have a good handle on how much CPU your application uses and it is not bursty then set a limit. In most other cases you are better off just setting a smart requests size and allowing the application to burst when it needs to, and simply keep an eye on areas where a noisy neighbor problem might happen and isolate those via node selectors if you need to. /rant

## PII Filtering

See [Architecture](ARCHITECTURE.md)

This is an area I do not have much expertise in though I know of the general process. It essentially comes down to sending your requests through a proxy first, which will be setup to analyze the request and remove anything that appears like PII. I got over my research on tooling in the linked Architecture doc.

## CICD

This is pretty standard, though I do like to note that CICD is actually 3 things, Continuous Integration, Continuous Delivery, and Continuous Deployment. My initial thoughts on steps:

### In PR
- AI code reviews as supplement to human reviews
- Run unit tests
- Run integration/E2E tests
    - If these are slow we might gate them behind a label or comment
- Run security scan on code/SBOM (I believe Snyk supports Kotlin and Gradle) and on Dockerfile
    - Snyk also supports terraform and k8s (helm and basic manifests)
- Linters
- The following steps I would normally separate into a terraform repo and gitops repo but they will be noted here for an example
    - Terraform plan and post output to PR
    - Run diff from gitops tool and post to PR

### On Merge
- Build container
    - Depending on the deployment model we might consider this a pre-release image
- Push container to registry
    - Depending on the deployment model we might push this to a staging registry to be further tested with E2E testing and deeper scanning then triggering a promotion to prod

Again depending on the deployment model I would set things up to happen a couple of ways. If we are tagging releases we would have another set of steps that would run to retag an image with the release tag. There is a lot of nuance around this and some teams prefer to just release with `$image-$shortSha` my preference is tagging releases, and setting up a stage environment to run deeper integration testing and have the generated image scanned. Once this is completed and we're happy the final step of the testing can be to promote the image to prod where we would have our gitops tool watching the image repo and automatically update the image. There is again some nuance here with needing up keep image updates and manifests in sync, that _could_ be accomplished with helm, or good hygiene on releasing bridge versions.

## Execution

I started with removing the README to not confuse claude, I don't want it jumping ahead and starting to solve things before I ask, or polluting the context.

- I had to do some fiddling to do to get gradle working, it has been awhile since I used it
    - This project looks to be using an older version of Java, springboot and gradle so some tinkering was required
    - I installed gradle 7.6.4 and set my Java to 11
    - Ran `gradle wrapper` to pull the jar, will check this in as it seems standard practice from my research
- I verified the project builds and tests pass
- Asked Claude to give me a summary of the codebase, extact prompts are in the [AI_LOG](AI_LOG.md)
- Claude was smart enough to deduce this was likely a test project, I instructed it to assume the application was complete.
- Asked Claude to build a dockerfile and instructed it to use multi-stage builds, non root users, and a distroless image that met our requirements.
    - The tags used by Calude were sufficient, the distroless images unfortunately only have limited tags `latest, nonroot, debug, debug-nonroot` and as seen we picked nonroot.
- Verified the docker image builds and runs manually
- Prompted Claude to generate some k8s manifests
    - I was pretty descriptive in my prompt, and honestly claude did a great job, it had a couple questionable decisions.
    - It assumed IRSA in EKS and not pod identity, this is not a huge issue so I left it but technically pod identity would be the way to go.
    - It defaulted to nginx for the Ingress, seeing as that is about to be deprecated and we are in AWS for my example I had claude update that to traefik after considering alb ingress and remembering it has to do tls termination there and I would prefer to keep that in cluster so we went with traefik.
- These manifests would be easy to port to a GitOps pipeline of choice later
- I went ahead and continued to have Claude generate the CICD
    - I did tell it to make the cursor code review non-blocking, this was bad wording and a mistake on my part, we would want to set branch protections and just make sure the cursor step is optional.
    - on that same note I was having some trouble recalling exactly how I implemented cursor before and decided a review from copilot would be sufficient.
    - I did note that on the tag workflow it uses a `v*` pattern for watching tags. I do like having the `v` there, but this might be something we need to modify on
    - Upon reviewing the actions that were being imported I noticed it hallucinated one, we fixed that
    - I also noticed some versions were old so I asked it to review why it was using outdated version in hopes that it would update if possible, and verify they all actually exist.
        - It did updated basically all of the versions but no indication of if they were compatible with our older version of gradle and java, this would need further testing.
        - Interestingly Claude remembered we had cursor even though I removed it, and noted the action was not available anymore.
- Finally I wanted to trim down the k8s example to something we could actually deploy with minikube, I decided to skip certificates as they can be troublesome in minikube without a lot of setup. As well we will skip ESO and deploy the secret directly.
    - This isn't ideal and in a more realistic setup we would want to use either kustomize with overlays or helm, or both, to use the same base for local testing and tweak some knobs to enable the features for production.
    - It would also be possible with enough time to make minikube function more closely to our production setup. This would ultimately be where I would want to end up but it is a bit outside the scope of this exercise.
    - Claude did include a dummy secret with instructions on how to edit it, I wasn't super happy with this so I had it remove the file and just give a command in the README to create the secret.
- At this point I had to stop and take a break as my 5 year old kept coming in to ask if I was done every 5 minutes, what I get for doing this on a Sunday!
- Created the PII proxy architecture document.

