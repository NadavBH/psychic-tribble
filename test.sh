#!/usr/bin/env bash
#pre-req

# Azure CLI providers + extension
az provider register -n Microsoft.ContainerInstance
az provider register -n Microsoft.StandbyPool
az extension add --upgrade -n standbypool

#Vars
#Adjust the three below if different
RG=guiddepoc-rg2
LOC=swedencentral
ACR=guiddepoc1
CPU=4
MEM=4
COUNT=10

PROFILE_NAME=poc-profile
POOL_NAME=poc-pool
IMAGE="guiddepoc1-hna6fgavgfa0gebk.azurecr.io/sample/bigimage:v2"
SUBID=$(az account show --query id -o tsv)

echo "=== Creating Container Group Profile ==="

# Creating Container Group Profile
az container container-group-profile create \
  --resource-group "$RG" \
  --name "$PROFILE_NAME" \
  --location "$LOC" \
  --image "$IMAGE" \
  --os-type Linux \
  --ip-address Public \
  --ports 80 \
  --cpu $CPU \
  --memory $MEM \
  --restart-policy Never \
  -o table

REV=$(az container container-group-profile show -g "$RG" -n "$PROFILE_NAME" --query revision -o tsv)
echo "Profile revision: $REV"
PROFILE_ID="/subscriptions/$SUBID/resourceGroups/$RG/providers/Microsoft.ContainerInstance/containerGroupProfiles/$PROFILE_NAME"

echo ""
echo "=== Creating Standby Pool ==="

#Create Standby Pool [or update]
az standby-container-group-pool create \
    --resource-group "$RG" \
    --location "$LOC" \
    --name "$POOL_NAME" \
    --max-ready-capacity $COUNT \
    --refill-policy always \
    --container-profile-id "$PROFILE_ID" \
    --profile-revision "$REV" \
    -o table
    
az standby-container-group-pool status -g "$RG" -n "$POOL_NAME" --version latest -o table
POOL_ID="/subscriptions/$SUBID/resourceGroups/$RG/providers/Microsoft.StandbyPool/standbyContainerGroupPools/$POOL_NAME"

echo ""
echo "=== Requesting Containers from Pool ==="

# Clear previous files
> cg_names.txt
> cg_creation_times.txt

# Request Container Count from Pool - Parallel execution for speed
NAMES=()
for i in $(seq 1 $COUNT); do
  NAME="aci-$i-$RANDOM"
  NAMES+=("$NAME")
  
  # Capture creation timestamp BEFORE initiating the create command
  CREATION_TIME=$(date -u +%Y-%m-%dT%H:%M:%S.%3NZ)
  echo "$NAME=$CREATION_TIME" >> cg_creation_times.txt
  
  echo "[$CREATION_TIME] Creating container group: $NAME"
  
  # Run in background for parallel creation
  {
    az container create \
      --resource-group "$RG" \
      --name "$NAME" \
      --location "$LOC" \
      --container-group-profile-id "$PROFILE_ID" \
      --container-group-profile-revision "$REV" \
      --standby-pool-profile-id "$POOL_ID" \
      --no-wait 2>&1 | sed "s/^/[$NAME] /" &
  }
  
  # Small delay to prevent API throttling
  sleep 0.2
done

# Wait for all background jobs to complete
wait

# Save container names
printf "%s\n" "${NAMES[@]}" > cg_names.txt

echo ""
echo "✅ Created ${#NAMES[@]} container groups. Names saved to cg_names.txt"
echo "✅ Creation times saved to cg_creation_times.txt"
echo ""
echo "Starting real-time monitoring to show deployment times..."
echo ""

# Immediately start monitoring for deployment times
./testmonitor.sh