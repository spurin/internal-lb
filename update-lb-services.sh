#!/bin/bash

# This script manages LoadBalancer services by creating ClusterIP services
# in the internal-lb namespace and using their IPs in the LoadBalancer status.
SLEEP_INTERVAL=5
INTERNAL_LB_NS="internal-lb"

while true; do
    # ========================================
    # PHASE 0: Ensure internal-lb namespace exists
    # ========================================
    if ! kubectl get namespace "$INTERNAL_LB_NS" &>/dev/null; then
        echo "Creating namespace $INTERNAL_LB_NS"
        kubectl create namespace "$INTERNAL_LB_NS"
    fi

    # Get all services across all namespaces (single API call)
    all_services=$(kubectl get svc --all-namespaces -o json)

    # ========================================
    # PHASE 1: Process LoadBalancer services needing assignment
    # ========================================
    while read -r svc; do
        [[ -z "$svc" ]] && continue

        namespace=$(echo "$svc" | jq -r '.metadata.namespace')
        name=$(echo "$svc" | jq -r '.metadata.name')
        clusterip_name="${namespace}-${name}"

        # Get ports used by the LoadBalancer
        readarray -t lb_ports < <(echo "$svc" | jq -r '.spec.ports[].port')

        # Find placeholder port (65535 down, avoiding LB ports)
        placeholder_port=65535
        while [[ " ${lb_ports[*]} " =~ " ${placeholder_port} " ]]; do
            ((placeholder_port--))
        done

        # Check if ClusterIP service exists
        existing_clusterip=$(echo "$all_services" | jq -c ".items[] | select(.metadata.namespace == \"$INTERNAL_LB_NS\") | select(.metadata.name == \"$clusterip_name\")")

        if [[ -z "$existing_clusterip" ]]; then
            # Create ClusterIP service
            echo "Creating ClusterIP service $INTERNAL_LB_NS/$clusterip_name for $namespace/$name"
            cat <<EOF | kubectl apply -f -
apiVersion: v1
kind: Service
metadata:
  name: ${clusterip_name}
  namespace: ${INTERNAL_LB_NS}
  labels:
    internal-lb/source-namespace: "${namespace}"
    internal-lb/source-name: "${name}"
spec:
  type: ClusterIP
  ports:
  - port: ${placeholder_port}
    targetPort: ${placeholder_port}
EOF
            # Get the newly created service to retrieve ClusterIP
            clusterip=$(kubectl get svc "$clusterip_name" -n "$INTERNAL_LB_NS" -o jsonpath='{.spec.clusterIP}')
        else
            clusterip=$(echo "$existing_clusterip" | jq -r '.spec.clusterIP')
        fi

        # Patch the LoadBalancer status with the ClusterIP
        if [[ -n "$clusterip" && "$clusterip" != "null" ]]; then
            status_patch="{\"status\":{\"loadBalancer\":{\"ingress\":[{\"ip\":\"$clusterip\"}]}}}"

            if kubectl patch svc "$name" -n "$namespace" --subresource=status --type=merge -p "$status_patch"; then
                echo "Assigned $clusterip to service $namespace/$name"
            else
                echo "ERROR: Failed to patch service $namespace/$name"
            fi
        else
            echo "ERROR: Could not get ClusterIP for $clusterip_name"
        fi

    done < <(echo "$all_services" | jq -c '.items[] | select(.spec.type == "LoadBalancer") | select(.status.loadBalancer.ingress == null or (.status.loadBalancer.ingress | length) == 0)')

    # ========================================
    # PHASE 2: Reconcile - handle deleted ClusterIP services
    # ========================================
    while read -r svc; do
        [[ -z "$svc" ]] && continue

        namespace=$(echo "$svc" | jq -r '.metadata.namespace')
        name=$(echo "$svc" | jq -r '.metadata.name')
        clusterip_name="${namespace}-${name}"

        # Check if corresponding ClusterIP service exists
        existing_clusterip=$(echo "$all_services" | jq -c ".items[] | select(.metadata.namespace == \"$INTERNAL_LB_NS\") | select(.metadata.name == \"$clusterip_name\")")

        if [[ -z "$existing_clusterip" ]]; then
            # ClusterIP was deleted, clear status so it gets recreated
            echo "ClusterIP $clusterip_name missing, clearing status for $namespace/$name"
            kubectl patch svc "$name" -n "$namespace" --subresource=status --type=merge -p='{"status":{"loadBalancer":{"ingress":null}}}' 2>/dev/null || true
        fi

    done < <(echo "$all_services" | jq -c '.items[] | select(.spec.type == "LoadBalancer") | select(.status.loadBalancer.ingress != null) | select((.status.loadBalancer.ingress | length) > 0)')

    # ========================================
    # PHASE 3: Cleanup orphaned ClusterIP services
    # ========================================
    while read -r svc; do
        [[ -z "$svc" ]] && continue

        clusterip_name=$(echo "$svc" | jq -r '.metadata.name')
        source_namespace=$(echo "$svc" | jq -r '.metadata.labels["internal-lb/source-namespace"]')
        source_name=$(echo "$svc" | jq -r '.metadata.labels["internal-lb/source-name"]')

        # Skip if labels are missing (not managed by us)
        if [[ "$source_namespace" == "null" || "$source_name" == "null" ]]; then
            continue
        fi

        # Check if source LoadBalancer still exists
        source_lb=$(echo "$all_services" | jq -c ".items[] | select(.metadata.namespace == \"$source_namespace\") | select(.metadata.name == \"$source_name\") | select(.spec.type == \"LoadBalancer\")")

        if [[ -z "$source_lb" ]]; then
            echo "Deleting orphaned ClusterIP service $INTERNAL_LB_NS/$clusterip_name (source $source_namespace/$source_name no longer exists)"
            kubectl delete svc "$clusterip_name" -n "$INTERNAL_LB_NS"
        fi

    done < <(echo "$all_services" | jq -c ".items[] | select(.metadata.namespace == \"$INTERNAL_LB_NS\")")

    sleep $SLEEP_INTERVAL
done
