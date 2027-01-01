#ifndef INCLUDE_INTERFACE_CHUD_CHUD_MANAGER_H
#define INCLUDE_INTERFACE_CHUD_CHUD_MANAGER_H

class c_chud_persistent_user_data;
class c_chud_manager
{
public:
    static void initialize();
    static __declspec(thread) c_chud_persistent_user_data *x_persistent_user_data;
};


#endif // INCLUDE_INTERFACE_CHUD_CHUD_MANAGER_H
