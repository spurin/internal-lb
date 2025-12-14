# internal-lb

`internal-lb` is a lightweight load balancer controller for Kubernetes that provides IPs for LoadBalancer services. It creates placeholder ClusterIP services in a dedicated `internal-lb` namespace and sets their IPs in the LoadBalancer's status, making services transition from `<pending>` to having an assigned IP.

## How It Works

`internal-lb` runs as a deployment in your cluster and performs the following on each iteration (every 5 seconds):

1. **Ensures the `internal-lb` namespace exists** - creates it if missing
2. **For each LoadBalancer service** without an assigned IP:
   - Creates a ClusterIP service in `internal-lb` namespace named `{source-namespace}-{source-name}`
   - Uses a placeholder port (65535 or highest unused)
   - Updates the LoadBalancer's `status.loadBalancer.ingress` with the ClusterIP
3. **Reconciles deleted ClusterIP services** - if a ClusterIP service is deleted, clears the LoadBalancer's status so it gets recreated
4. **Cleans up orphaned ClusterIP services** - if a LoadBalancer is deleted, removes the corresponding ClusterIP service

### Architecture

```
LoadBalancer Service (any namespace)     ClusterIP Service (internal-lb namespace)
┌─────────────────────────────────┐      ┌────────────────────────────────────┐
│ name: nginx                     │      │ name: default-nginx                │
│ namespace: default              │ ───▶ │ namespace: internal-lb             │
│ type: LoadBalancer              │      │ type: ClusterIP                    │
│ status.loadBalancer.ingress:    │      │ clusterIP: 10.43.x.x               │
│   - ip: 10.43.x.x               │      │ port: 65535 (placeholder)          │
└─────────────────────────────────┘      └────────────────────────────────────┘
```

### Stateless Design

The controller is stateless - it rebuilds its understanding of the cluster on every iteration by querying the Kubernetes API. This means:

- **Pod restarts** are handled automatically
- **Deleted ClusterIP services** trigger recreation on the next iteration
- **Deleted LoadBalancer services** trigger cleanup of orphaned ClusterIP services

## Installation

To install `internal-lb` in your Kubernetes cluster:

```bash
kubectl apply -f https://raw.githubusercontent.com/spurin/internal-lb/main/internal-lb.yaml
```

## Uninstallation

To remove internal-lb from your Kubernetes cluster:

```bash
kubectl delete -f https://raw.githubusercontent.com/spurin/internal-lb/main/internal-lb.yaml
kubectl delete namespace internal-lb
```

## Example Usage

With internal-lb running, LoadBalancer services will be assigned a ClusterIP:

```
root@control-plane:~# kubectl get service
NAME         TYPE           CLUSTER-IP      EXTERNAL-IP   PORT(S)          AGE
kubernetes   ClusterIP      10.43.0.1       <none>        443/TCP          3h4m
nginx        LoadBalancer   10.43.199.136   10.43.50.100  8080:30803/TCP   23s

root@control-plane:~# kubectl get svc -n internal-lb
NAME            TYPE        CLUSTER-IP     PORT(S)
default-nginx   ClusterIP   10.43.50.100   65535/TCP
```

## Logging

The internal-lb pod logs its actions:

```
Creating namespace internal-lb
Creating ClusterIP service internal-lb/default-nginx for default/nginx
Assigned 10.43.50.100 to service default/nginx
Deleting orphaned ClusterIP service internal-lb/staging-api (source staging/api no longer exists)
```

## Edge Cases

| Scenario | Behavior |
|----------|----------|
| LoadBalancer deleted | Orphan cleanup removes corresponding ClusterIP |
| ClusterIP deleted manually | Next iteration clears status and recreates |
| internal-lb namespace deleted | Recreated on next iteration |
| Pod restarts | State rebuilt from Kubernetes, no data loss |

## Naming Convention

ClusterIP services are created with:
- **Name**: `{source-namespace}-{source-name}`
- **Labels**:
  - `internal-lb/source-namespace`: Original namespace
  - `internal-lb/source-name`: Original service name

## Configuration

The default configuration operates in the `kube-system` namespace. To customise:

```bash
git clone https://github.com/spurin/internal-lb.git
# Edit internal-lb.yaml as needed
kubectl apply -f internal-lb.yaml
```
