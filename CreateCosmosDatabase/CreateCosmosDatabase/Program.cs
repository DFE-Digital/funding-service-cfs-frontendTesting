using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.ComponentModel.DataAnnotations;
using System.Linq;
using System.Threading.Tasks;
using McMaster.Extensions.CommandLineUtils;
using Microsoft.ApplicationInsights;
using Microsoft.ApplicationInsights.Extensibility;
using Microsoft.Azure.Cosmos;
using Serilog;
using Serilog.Events;

namespace CalculateFunding.CreateCosmosDatabase
{
    class Program
    {
        [Required]
        [Option("--ai <AIKEY>", Description = "The Application Insights Instrumentation Key")]
        public string ApplicationInsightsKey { get; }

        [Required]
        [Option("--c <COSMOSDB>", Description = "The Cosmos Db Name")]
        public string CosmosDbName { get; }

        [Required]
        [Option("--ck <COSMOSKEY>", Description = "The Key to the Cosmos Database")]
        public string CosmosKey { get; }

        public static int Main(string[] args)
        {
            return MainAsync(args).GetAwaiter().GetResult();
        }

        public static async Task<int> MainAsync(string[] args)
        {
            return await CommandLineApplication.ExecuteAsync<Program>(args);
        }

        private async Task<int> OnExecute()
        {
            Console.WriteLine("Creating logger");
            ILogger log = InitialiseLogger(ApplicationInsightsKey);

            if (log == null)
            {
                Console.WriteLine("ILogger is null");
                return -1;
            }

            try
            {
                Console.WriteLine("Connecting to Cosmos Database");
                string cosmosEndpoint = $"https://{CosmosDbName}.documents.azure.com";
                CosmosClient client = new CosmosClient(cosmosEndpoint, CosmosKey);
                DatabaseResponse databaseResponse = await client.CreateDatabaseIfNotExistsAsync("calculate-funding");
                Database database = databaseResponse.Database;

                Console.WriteLine("Ensuring Standard containers are created");
                await CreateContainers(
                    database,
                    new (string Name, string PartitionKey)[]
                    {
                        ("specs", null),
                        ("calcs", null),
                        ("datasets", null),
                        ("profiling", null)
                    },
                    null,
                    log);

                // Updating calcs
                Console.WriteLine("Updating calcs container");
                await UpdateContainer(database,
                    "calcs",
                    IndexingMode.Consistent,
                    log,
                    compositeIndexes: new Collection<Collection<CompositePath>>
                    {
                        // ReadDocumentByIdAsync
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/documentType"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/id"
                            },
                        },
                        // GetCalculationsBySpecificationId
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/documentType"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/deleted"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/specificationId"
                            }
                        },
                        // GetCalculationsBySpecificationIdAndCalculationName
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/documentType"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/deleted"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/specificationId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/current/name"
                            }
                        },
                        // Query by Status
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/documentType"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/calculationType"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/current/publishStatus"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/specificationId"
                            }
                        },
                        // GetCalculationsMetatadataBySpecificationId
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/specificationId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/documentType"
                            }
                        },
                        // Get Version
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/entityId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/documentType"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/deleted"
                            }
                        }
                    });

                // Create unlimited sized container for providersourcedatasets
                Console.WriteLine("Creating ProviderDataSets container");
                await CreateContainers(database,
                    new (string Name, string PartitionKey)[]
                    {(
                        "providerdatasets",
                        "/content/providerId"
                    )},
                    1100,
                    log
                );

                Console.WriteLine("Updating ProviderDataSets container");

                await UpdateContainer(database,
                    "providerdatasets",
                    IndexingMode.Consistent,
                    log,
                    new Collection<IncludedPath>
                    {
                        new IncludedPath{ Path="/documentType/?" },
                        new IncludedPath{ Path="/deleted/?" },
                        new IncludedPath{ Path="/content/providerId/?" },
                        new IncludedPath{ Path="/content/specificationId/?" },
                        new IncludedPath{ Path="/content/dataRelationship/id/?" }
                    },
                    "/content/providerId");

                // Create unlimited sized container for calculationresults
                Console.WriteLine("Creating CalculationResults container");
                await CreateContainers(database,
                    new (string Name, string PartitionKey)[]
                    {(
                        "calculationresults",
                        "/content/provider/id"
                    )},
                    1100,
                    log
                );

                Console.WriteLine("Updating CalculationResults container");

                await UpdateContainer(database,
                    "calculationresults",
                    IndexingMode.Consistent,
                    log,
                    new Collection<IncludedPath>
                    {
                        new IncludedPath{ Path="/documentType/?" },
                        new IncludedPath{ Path="/deleted/?" },
                        new IncludedPath{ Path="/content/provider/id/?" },
                        new IncludedPath{ Path="/content/specificationId/?" },
                        new IncludedPath{ Path="/content/specifications/id/?"}
                    },
                    "/content/provider/id",
                    compositeIndexes: new Collection<Collection<CompositePath>>
                    {
                        //CheckHasNewResultsForSpecificationIdAndTime and ProviderResultsBatchProcessing
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/specificationId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/updatedAt"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/provider/ukPrn"
                            },
                        },
                        // ReadLastUpdated
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/documentType"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/specificationId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/updatedAt"
                            },
                        }
                    });

                // Create unlimited sized container for users
                Console.WriteLine("Creating Users container");
                await CreateContainers(database,
                    new (string Name, string PartitionKey)[]
                    {(
                        "users",
                        "/content/userId"
                    )},
                    1100,
                    log
                );

                // Create unlimited sized container for dataset aggregations
                Console.WriteLine("Creating Dataset Aggregations container");
                await CreateContainers(database,
                    new (string Name, string PartitionKey)[]
                    {(
                        "datasetaggregations",
                        "/content/specificationId"
                    )},
                    1100,
                    log
                );

                // Create unlimited sized container for job defibitions
                Console.WriteLine("Creating Job definitions container");
                await CreateContainers(database,
                    new (string Name, string PartitionKey)[]
                    {(
                        "jobdefinitions",
                        null
                    )},
                    1100,
                    log
                );

                // Create unlimited sized container for cosmos scaling config
                Console.WriteLine("Creating cosmos scaling config container");
                await CreateContainers(database,
                    new (string Name, string PartitionKey)[]
                    {(
                        "cosmosscalingconfig",
                        null
                    )},
                    1100,
                    log
                );

                // Create unlimited sized container for jobs
                Console.WriteLine("Creating Jobs container");
                await CreateContainers(database,
                    new (string Name, string PartitionKey)[]
                    {(
                        "jobs",
                        "/content/jobId"
                    )},
                    1100,
                    log);

                Console.WriteLine("Updating Jobs container");

                await UpdateContainer(database,
                    "jobs",
                    IndexingMode.Consistent,
                    log,
                    new Collection<IncludedPath>
                    {
                        new IncludedPath{ Path="/documentType/?" },
                        new IncludedPath{ Path="/deleted/?" },
                        new IncludedPath{ Path="/content/jobid/?" },
                        new IncludedPath{ Path="/content/specificationId/?" },
                        new IncludedPath{ Path="/content/jobDefinitionId/?" },
                        new IncludedPath{ Path="/content/runningStatus/?" },
                        new IncludedPath{ Path="/content/completionStatus/?" },
                        new IncludedPath{ Path="/content/parentJobId/?" },
                        new IncludedPath{ Path="/content/created/?" },
                    },
                    "/content/jobId",
                    compositeIndexes: new Collection<Collection<CompositePath>>
                    {
                        // Find running jobs
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/documentType"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/deleted"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Descending,
                                Path = "/content/created"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/runningStatus"
                            }
                        },
                        // Latest jobs
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/documentType"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/deleted"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Descending,
                                Path = "/content/specificationId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/jobDefinitionId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/created"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/completionStatus"
                            }
                        },
                        // Latest job by trigger entity id
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/documentType"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/deleted"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Descending,
                                Path = "/content/specificationId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/trigger/entityId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/created"
                            }
                        }
                    });

                // Create unlimited sized container for Provider Versions Metadata
                Console.WriteLine("Creating Provider Versions Metadata container");
                await CreateContainers(database,
                    new (string Name, string PartitionKey)[]
                    {(
                        "providerversionsmetadata",
                        null
                    )},
                    1100,
                    log
                );

                // Create unlimited sized container for Policiy info
                Console.WriteLine("Creating Policy container");
                await CreateContainers(database,
                    new (string Name, string PartitionKey)[]
                    {(
                        "policy",
                        "/content/id"
                    )},
                    1100,
                    log
                );

                // Create unlimited sized container for the Template Builder
                Console.WriteLine("Creating Template Builder container");
                await CreateContainers(database,
                    new (string Name, string PartitionKey)[]
                    {(
                        "templatebuilder",
                        null
                    )},
                    1100,
                    log
                );

                // Create unlimited sized container for published funding info
                Console.WriteLine("Creating Published Funding container");
                await CreateContainers(database,
                    new (string Name, string PartitionKey)[]
                    {(
                        "publishedfunding",
                        "/content/partitionKey"
                    )},
                    1100,
                    log
                );

                Console.WriteLine("Updating Published Funding container");

                //added composite index to move external query away from search index to cosmos
                await UpdateContainer(database,
                    documentcontainerId: "publishedfunding",
                    indexingMode: IndexingMode.Consistent,
                    partitionKey: "/content/partitionKey",
                    includePaths: new Collection<IncludedPath>()
                    {
                        new IncludedPath()
                        {
                            // For published funding (in external API) paging
                            Path = "/content/variationReasons/[]/?",
                        }
                    },
                    compositeIndexes: new Collection<Collection<CompositePath>>
                    {
                        //for published funding (in external api) paging
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/documentType"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/statusChangedDate"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/id"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/fundingStreamId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/fundingPeriod/id"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/groupingReason"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/deleted"
                            }
                        },
                        // For versioning of entities, lookup up next ID
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/entityId",
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/documentType"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/deleted"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Descending,
                                Path = "/content/version"
                            },
                        },
                        //remaining indexes to support undo
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/documentType"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/updatedAt"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/correlationId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/deleted"
                            }
                        },
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/documentType"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Descending,
                                Path = "/updatedAt"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/statusChangedDate"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/fundingStreamId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/fundingPeriod/id"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/groupingReason"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/status"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/deleted"
                            }
                        }, 
                        //for published provider paging
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/documentType"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Descending,
                                Path = "/updatedAt"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/current/fundingStreamId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/current/fundingPeriodId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/deleted"
                            },
                        },
                        //for published provider version paging
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/documentType"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Descending,
                                Path = "/updatedAt"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/fundingStreamId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/fundingPeriodId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/providerId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/status"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/deleted"
                            },
                        },
                        //for published funding version nearest older index
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/documentType"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Descending,
                                Path = "/updatedAt"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/fundingStreamId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/fundingPeriod/id"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/organisationGroupTypeIdentifier"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/organisationGroupIdentifierValue"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/groupingReason"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/deleted"
                            }
                        },
                        //for published funding order by for csv reports
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/current/organisationGroupTypeCode"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Descending,
                                Path = "/content/current/date"
                            }
                        },
                        //for published funding version order by for csv reports
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/organisationGroupTypeCode"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Descending,
                                Path = "/content/date"
                            }
                        },
                        // For api/publishedproviderfundinglinedetails/:specificationId/:providerId/:fundingStreamId - removed once refactored when fundingPeriodId is added
                        new Collection<CompositePath>
                        {
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/documentType"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Descending,
                                Path = "/deleted"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/current/providerId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/current/fundingStreamId"
                            },
                            new CompositePath
                            {
                                Order = CompositePathSortOrder.Ascending,
                                Path = "/content/current/specificationId"
                            },
                        },
                    },
                    log: log);

                return 0;
            }
            catch (Exception ex)
            {
                Console.WriteLine($"Error - {ex.Message}");
                return -1;
            }
        }

        private static async Task CreateContainers(Database database, (string Name, string PartitionKey)[] containerNames, int? throughput, ILogger log)
        {
            foreach ((string Name, string PartitionKey) container in containerNames)
            {
                log.Information($"Ensuring container Exists: {container.Name}");

                await database.CreateContainerIfNotExistsAsync(container.Name, container.PartitionKey ?? PartitionKey.SystemKeyPath, throughput);
            }
        }

        private static async Task UpdateContainer(Database database,
            string documentcontainerId,
            IndexingMode indexingMode,
            ILogger log,
            Collection<IncludedPath> includePaths = null,
            string partitionKey = null,
            Collection<ExcludedPath> excludePaths = null,
            Collection<Collection<CompositePath>> compositeIndexes = null)
        {
            ContainerResponse containerResponse = await database.CreateContainerIfNotExistsAsync(documentcontainerId, partitionKey ?? PartitionKey.SystemKeyPath);

            if (containerResponse.Resource == null)
            {
                string error = $"container '{documentcontainerId}' not found in database '{database.Id}'. ";

                throw new InvalidOperationException(error);
            }

            var indexingPolicy = containerResponse.Resource.IndexingPolicy;

            indexingPolicy.IndexingMode = indexingMode;

            includePaths?.ToList().ForEach(x =>
            {
                if (!indexingPolicy.IncludedPaths.Any(_ => _.Path == x.Path))
                {
                    indexingPolicy.IncludedPaths.Add(x);
                }
            });

            excludePaths?.ToList().ForEach(x =>
            {
                if (!indexingPolicy.ExcludedPaths.Any(_ => _.Path == x.Path))
                {
                    indexingPolicy.ExcludedPaths.Add(x);
                }
            });

            indexingPolicy.CompositeIndexes.Clear();

            CompositeIndexComparer compositeIndexComparer = new CompositeIndexComparer();

            foreach (var compositeIndex in (compositeIndexes ?? new Collection<Collection<CompositePath>>()))
            {

                //NB if you add new properties etc. this will leave the old composite index behind
                //but is here to guard against forcing index rebuilds when they're not needed most of the time
                //as the composite indexes are not all that volatile in their definition
                if (indexingPolicy.CompositeIndexes.Contains(compositeIndex,
                    compositeIndexComparer))
                {
                    continue;
                }

                indexingPolicy.CompositeIndexes.Add(compositeIndex);
            }

            await containerResponse.Container.ReplaceContainerAsync(containerResponse.Resource);

            log.Information($"container '{documentcontainerId}' updated.");
        }

        private class CompositeIndexComparer : IEqualityComparer<Collection<CompositePath>>
        {
            public bool Equals(Collection<CompositePath> x, Collection<CompositePath> y)
            {
                return GetHashCode(x).Equals(GetHashCode(y));
            }

            public int GetHashCode(Collection<CompositePath> obj)
            {
                unchecked
                {
                    int hashCode = 0;

                    foreach (var compositePath in obj?.OrderBy(_ => _.Path).ToArray())
                    {
                        hashCode = HashCode.Combine(hashCode, compositePath.Path.GetHashCode(), compositePath.Order.GetHashCode());
                    }

                    return hashCode;
                }
            }
        }

        private static ILogger InitialiseLogger(string appInsightsInstrumentationKey)
        {
            TelemetryClient telemetryClient = new TelemetryClient(new TelemetryConfiguration
            {
                InstrumentationKey = appInsightsInstrumentationKey,
            });

            telemetryClient.InstrumentationKey = appInsightsInstrumentationKey;

            return new LoggerConfiguration()
                .WriteTo.ApplicationInsightsTraces(telemetryClient, LogEventLevel.Verbose, null, null)
                .CreateLogger();
        }
    }
}
