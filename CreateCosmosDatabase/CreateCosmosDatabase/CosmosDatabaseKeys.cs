using Newtonsoft.Json;

namespace CalculateFunding.CreateCosmosDatabase
{
    public class CosmosDatabaseKeys
    {
        [JsonProperty("primaryMasterKey")]
        public string PrimaryMasterKey { get; set; }

        [JsonProperty("secondaryMasterKey")]
        public string SecondaryMasterKey { get; set; }

        [JsonProperty("primaryReadonlyMasterKey")]
        public string PrimaryReadonlyMasterKey { get; set; }

        [JsonProperty("secondaryReadonlyMasterKey")]
        public string SecondaryReadonlyMasterKey { get; set; }
    }
}
