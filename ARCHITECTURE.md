# PII Proxy Filter

This is not an area of expertise for me, but I am familiar with the idea of using a proxy for filtering
so it is what I am going to fall back on. There are a few choices on how to accomplish this, and I
want to expand more on the pros and cons of some approaches at the end but here is the architecture
I landed on for our PII filtering.

## Architecture

We will go with a proxy service that we run internally. After some research a good candidate seems to
be LiteLLM, it seems like a reasonably popular product, and has a simple guardrail extension for Presidio
which is an OSS product that does PII filtering. With these two we should be able to have a highly
scalable, high availability proxy to filter our requests through. LiteLLM supports OpenAPI out of
the box but also supports other LLMs so if we wanted to include more models in the future it would
be trivial from a filtering standpoint to enable them.

We would deploy LiteLLM to our Kubernetes cluster, and attach Presidio as a sidecar in the pod. This
will enable us to scale our proxy similar to our application, and they can be deployed together if
there is a need to deploy elsewhere (more regions, testing envs, etc...) and could be part of a
turn key solution if we start building a platform.

Basic flow in our setup, this is simplified to get the main flow across.

![Request flow](proxy-diagram.png)

LiteLLM does require some dependencies that would make it difficult to run itself as a sidecar and
really is better off as a standalone deployment. I am not sure of the entire landscape here and if
I were deploying this I would do some PoCs for this and probably some other products like using
Istio for inspection and filtering, or something more FOSS friendly.

## Alternatives

Some other ideas I mentally explored before digging in.

### Filter in our application

We could either write our own internal filtering (not really ideal unless we have expertise) or pull
in some library that we could filter our prompts through and just do it right at the source. This
does incur more overhead on developers, make the application more bloated, and makes rolling out
new rules/policies trickier. It could work but is not ideal, but would get it right away with
basically no leakage assuming our filtering works.

### Sidecar filtering

This seems like a great solution on first look. The traffic never leaves the network namespace before
being filtered, we just send all requests to localhost to be filtered and sent off, and it scales 1:1
with our application.

The reality is that sidecars are hard to scale and manage properly. You are linked to a 1:1 deployment
for the application and the proxy, if you need to update one the other goes down too, it puts even
tighter coupling between them. Overall it works and is simple to an extent but is not as flexible as
a discrete deployment for the proxy.

### External service

This is my least favorite. While it eases the management of the resources, unless we are able to run
an "appliance" locally that is maintained by the vendor then we are send our PII out of our network.
This would also likely be a significant cost to us, and while LiteLLM has a paid offering (and may rugpull
the free offering at some point) it is at least run in our own infrastructure, and we control the 
surrounding security.

### Istio filtering

This one I would need more research to understand if it is even feasible. Istio has some advanced ways
of inspecting and filtering traffic if you are running a service mesh and has been starting to implement
inference stuff lately, so there may be a chance this could work and would be entirely open source.
However this would also likely be a burden to maintain compared to a targeted solution like LiteLLM.
