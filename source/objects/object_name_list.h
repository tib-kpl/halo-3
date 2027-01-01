#ifndef OBJECTS_OBJECT_NAME_LIST_H
#define OBJECTS_OBJECT_NAME_LIST_H

// g_object_name_list: the object index placed under each scenario object name, indexed by name index
extern "C"
{
    extern __declspec(thread) long *g_object_name_list;
}

static __forceinline long *tls_object_name_list()
{
    return g_object_name_list;
}

#endif // OBJECTS_OBJECT_NAME_LIST_H
