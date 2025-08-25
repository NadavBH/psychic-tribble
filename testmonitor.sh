#!/usr/bin/env bash
# ACI deployment time monitoring - Shows time from creation to availability
set -euo pipefail

# Configuration
SUBID=$(az account show --query id -o tsv)
RG=${RG:-guiddepoc-rg2}
API="2023-05-01"
NAMES_FILE="cg_names.txt"
CREATION_TIMES_FILE="cg_creation_times.txt"

# Color codes
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# Check required files
if [[ ! -f "$NAMES_FILE" || ! -f "$CREATION_TIMES_FILE" ]]; then
    echo "Error: Required files not found. Run test.sh first." >&2
    exit 1
fi

# Read container names and creation times
mapfile -t NAMES < "$NAMES_FILE"
declare -A CREATION_TIMES
while IFS='=' read -r name timestamp; do
    CREATION_TIMES["$name"]="$timestamp"
done < "$CREATION_TIMES_FILE"

echo "=== Container Deployment Time Analysis ==="
echo "Monitoring ${#NAMES[@]} containers from creation to availability"
echo ""

# Utility functions
to_epoch() { 
    date -u -d "$1" +%s 2>/dev/null || echo "0"
}

# Main monitoring loop
declare -A READY_TIMES
declare -A DEPLOY_TIMES
declare -A FIRST_RUNNING
MONITORING=true
START_TIME=$(date +%s)
MAX_WAIT=60  # Reduced to 60 seconds

echo "Checking container readiness..."
echo ""

while $MONITORING; do
    ALL_READY=true
    
    for CG in "${NAMES[@]}"; do
        # Skip if already marked as ready
        [[ -n "${DEPLOY_TIMES[$CG]:-}" ]] && continue
        
        ALL_READY=false
        
        # Get container status
        URL="https://management.azure.com/subscriptions/$SUBID/resourceGroups/$RG/providers/Microsoft.ContainerInstance/containerGroups/$CG?api-version=$API"
        
        if JSON=$(az rest --method get --url "$URL" 2>/dev/null); then
            STATE=$(jq -r '.properties.instanceView.state // "Unknown"' <<<"$JSON")
            IP=$(jq -r '.properties.ipAddress.ip // ""' <<<"$JSON")
            
            # Track when container first becomes Running
            if [[ "$STATE" == "Running" && -z "${FIRST_RUNNING[$CG]:-}" ]]; then
                FIRST_RUNNING[$CG]=$(date -u +%Y-%m-%dT%H:%M:%S.%3NZ)
            fi
            
            # Consider container ready when:
            # 1. State is Running AND
            # 2. IP is assigned AND
            # 3. We can reach the health endpoint OR logs show ready
            if [[ "$STATE" == "Running" && -n "$IP" ]]; then
                READY=false
                READY_TIME=""
                
                # Try HTTP health check first (fastest)
                if curl -s -f --max-time 2 "http://${IP}:80/health" >/dev/null 2>&1; then
                    READY=true
                    READY_TIME="${FIRST_RUNNING[$CG]:-$(date -u +%Y-%m-%dT%H:%M:%S.%3NZ)}"
                # Fallback to checking if nginx is responding
                elif curl -s -f --max-time 2 "http://${IP}:80/" >/dev/null 2>&1; then
                    READY=true
                    READY_TIME="${FIRST_RUNNING[$CG]:-$(date -u +%Y-%m-%dT%H:%M:%S.%3NZ)}"
                # Last resort: check logs
                elif logs=$(az container logs --resource-group "$RG" --name "$CG" 2>/dev/null); then
                    if [[ -n "$logs" ]]; then
                        # Look for any indication the app started
                        if echo "$logs" | grep -q "APPLICATION_READY\|Starting nginx\|nginx"; then
                            READY=true
                            # Try to extract timestamp from logs
                            if ready_line=$(echo "$logs" | grep -E "APPLICATION_READY|Starting nginx" | head -n1); then
                                if extracted_time=$(echo "$ready_line" | grep -o '^[0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}T[0-9]\{2\}:[0-9]\{2\}:[0-9]\{2\}\.[0-9]\{3\}Z'); then
                                    READY_TIME="$extracted_time"
                                else
                                    READY_TIME="${FIRST_RUNNING[$CG]:-$(date -u +%Y-%m-%dT%H:%M:%S.%3NZ)}"
                                fi
                            else
                                READY_TIME="${FIRST_RUNNING[$CG]:-$(date -u +%Y-%m-%dT%H:%M:%S.%3NZ)}"
                            fi
                        fi
                    fi
                fi
                
                if [[ "$READY" == true && -n "$READY_TIME" ]]; then
                    # Calculate deployment time
                    creation_epoch=$(to_epoch "${CREATION_TIMES[$CG]}")
                    ready_epoch=$(to_epoch "$READY_TIME")
                    deploy_seconds=$((ready_epoch - creation_epoch))
                    
                    # Sanity check - if deployment time is negative or too large, use first running time
                    if (( deploy_seconds < 0 || deploy_seconds > 300 )); then
                        ready_epoch=$(to_epoch "${FIRST_RUNNING[$CG]:-$(date -u +%Y-%m-%dT%H:%M:%S.%3NZ)}")
                        deploy_seconds=$((ready_epoch - creation_epoch))
                    fi
                    
                    DEPLOY_TIMES[$CG]=$deploy_seconds
                    
                    # Print immediate result
                    printf "${GREEN}✓${NC} %-20s: Deployment took ${GREEN}%d seconds${NC} (IP: %s)\n" \
                        "$CG" "$deploy_seconds" "${IP:-no-ip}"
                fi
            fi
        fi
    done
    
    # Check if all containers are ready or timeout
    CURRENT_TIME=$(date +%s)
    if $ALL_READY || (( CURRENT_TIME - START_TIME > MAX_WAIT )); then
        MONITORING=false
    else
        sleep 0.5  # Check more frequently
    fi
done

echo ""
echo "=== Final Deployment Statistics ==="
echo ""

# Calculate statistics
total=0
count=0
min=999999
max=0

printf "%-25s %15s %20s\n" "Container" "Deploy Time" "Status"
printf "%-25s %15s %20s\n" "-------------------------" "---------------" "--------------------"

for CG in "${NAMES[@]}"; do
    if [[ -n "${DEPLOY_TIMES[$CG]:-}" ]]; then
        deploy_time="${DEPLOY_TIMES[$CG]}"
        total=$((total + deploy_time))
        count=$((count + 1))
        (( deploy_time < min )) && min=$deploy_time
        (( deploy_time > max )) && max=$deploy_time
        
        # Color based on performance
        if (( deploy_time <= 5 )); then
            color="$GREEN"
        elif (( deploy_time <= 10 )); then
            color="$YELLOW"
        else
            color="$RED"
        fi
        
        printf "%-25s ${color}%15s${NC} %20s\n" "$CG" "${deploy_time}s" "✓ Ready"
    else
        # Try to provide more info for non-ready containers
        URL="https://management.azure.com/subscriptions/$SUBID/resourceGroups/$RG/providers/Microsoft.ContainerInstance/containerGroups/$CG?api-version=$API"
        if JSON=$(az rest --method get --url "$URL" 2>/dev/null); then
            STATE=$(jq -r '.properties.instanceView.state // "Unknown"' <<<"$JSON")
            printf "%-25s %15s ${RED}%20s${NC}\n" "$CG" "-" "✗ $STATE"
        else
            printf "%-25s %15s ${RED}%20s${NC}\n" "$CG" "-" "✗ Not Found"
        fi
    fi
done

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

if (( count > 0 )); then
    avg=$((total / count))
    echo ""
    echo "${GREEN}✅ Deployment Performance Summary:${NC}"
    echo "  • Successful deployments: $count/${#NAMES[@]}"
    echo "  • Average deployment time: ${avg} seconds"
    echo "  • Fastest deployment: ${min} seconds"
    echo "  • Slowest deployment: ${max} seconds"
    echo ""
    
    if (( avg <= 5 )); then
        echo "${GREEN}🚀 EXCELLENT: Containers deploy in ~${avg}s with standby pool!${NC}"
    elif (( avg <= 10 )); then
        echo "${YELLOW}⚡ GOOD: Containers deploy in ~${avg}s with standby pool${NC}"
    else
        echo "${RED}⚠️  SLOW: Containers taking ~${avg}s to deploy${NC}"
    fi
else
    echo "${RED}❌ No containers became ready within the timeout period${NC}"
    echo ""
    echo "Debugging information:"
    for CG in "${NAMES[@]}"; do
        echo "  Checking $CG..."
        URL="https://management.azure.com/subscriptions/$SUBID/resourceGroups/$RG/providers/Microsoft.ContainerInstance/containerGroups/$CG?api-version=$API"
        if JSON=$(az rest --method get --url "$URL" 2>/dev/null); then
            STATE=$(jq -r '.properties.instanceView.state // "Unknown"' <<<"$JSON")
            IP=$(jq -r '.properties.ipAddress.ip // ""' <<<"$JSON")
            echo "    State: $STATE, IP: ${IP:-none}"
        fi
    done
fi

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"