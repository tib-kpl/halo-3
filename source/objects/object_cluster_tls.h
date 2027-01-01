#ifndef INCLUDE_OBJECTS_OBJECT_CLUSTER_TLS_H
#define INCLUDE_OBJECTS_OBJECT_CLUSTER_TLS_H

#include "structures/cluster_partition_types.h"

extern __declspec(thread) cluster_partition noncollideable_object_cluster_partition;

extern __declspec(thread) cluster_partition collideable_object_cluster_partition;

#endif // INCLUDE_OBJECTS_OBJECT_CLUSTER_TLS_H
