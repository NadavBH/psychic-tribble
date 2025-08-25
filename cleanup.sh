RG=guiddepoc-rg2
LOC=swedencentral
PROFILE_NAME=poc-profile
POOL_NAME=poc-pool

# Delete all container instances created by test.sh
if [ -f "$HOME/guidde/cg_names.txt" ]; then
    echo "Deleting container instances..."
    while IFS= read -r container_name; do
        echo "Deleting container: $container_name"
        az container delete --resource-group $RG --name "$container_name" --yes
    done < "$HOME/guidde/cg_names.txt"
fi

az standby-container-group-pool delete --resource-group $RG --name $POOL_NAME --yes
az container container-group-profile delete --resource-group $RG --name $PROFILE_NAME --yes
rm -rf $HOME/guidde/cg_names.txt