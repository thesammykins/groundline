// Runs one SQL statement in DJI Fly's own mission list. Android loads this into DJI Fly with `am attach-agent`, because no
// other app may open that database.
//
// Options: TOKEN|DATABASE|STATEMENT_FILE. The file's first line is the SQL, and each later line is one bound value.
// It commits only when the statement changes exactly one row, and runs nothing while a drone is connected. TOKEN alone only
// says whether one is. `MissionList` reads the outcome from the log, by its token.
// Nothing private is logged: no values, and no messages from errors, which can quote them.
#include <android/log.h>
#include <jni.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define LOG(...) __android_log_print(ANDROID_LOG_INFO, "GroundlineList", __VA_ARGS__)
#define MOST_LINES 33

static int failed(JNIEnv *env, const char *token, const char *step) {
    if (!(*env)->ExceptionCheck(env)) return 0;
    (*env)->ExceptionClear(env);
    LOG("%s failed %s", token, step);
    return 1;
}

// Whether DJI Fly is hearing from a drone, from the same field its own connection log follows. Only a clear yes counts: a DJI Fly
// that keeps this somewhere else must not stop a pilot who has no drone on.
static int hasDrone(JNIEnv *env) {
#define P3 "uav/midware/data/manager/P3/"
    jobject app = NULL, loader = NULL, link = NULL, event = NULL, name = NULL;
    jclass type = NULL;
    jmethodID method = NULL;
    jfieldID field = NULL;
    int found = (type = (*env)->FindClass(env, "android/app/ActivityThread"))
        && (method = (*env)->GetStaticMethodID(env, type, "currentApplication", "()Landroid/app/Application;"))
        && (app = (*env)->CallStaticObjectMethod(env, type, method)) && !(*env)->ExceptionCheck(env)
        && (method = (*env)->GetMethodID(env, (*env)->GetObjectClass(env, app), "getClassLoader", "()Ljava/lang/ClassLoader;"))
        && (loader = (*env)->CallObjectMethod(env, app, method)) && !(*env)->ExceptionCheck(env)
        && (method = (*env)->GetMethodID(env, (*env)->GetObjectClass(env, loader), "loadClass", "(Ljava/lang/String;)Ljava/lang/Class;"))
        && (type = (*env)->CallObjectMethod(env, loader, method, (*env)->NewStringUTF(env, "uav.midware.data.manager.P3.UAVPackManager")))
        && !(*env)->ExceptionCheck(env)
        && (field = (*env)->GetFieldID(env, type, "curCameraEvent", "L" P3 "DataCameraEvent;"))
        && (method = (*env)->GetStaticMethodID(env, type, "getInstance", "()L" P3 "UAVPackManager;"))
        && (link = (*env)->CallStaticObjectMethod(env, type, method)) && !(*env)->ExceptionCheck(env)
        && (event = (*env)->GetObjectField(env, link, field))
        && (method = (*env)->GetMethodID(env, (*env)->GetObjectClass(env, event), "name", "()Ljava/lang/String;"))
        && (name = (*env)->CallObjectMethod(env, event, method)) && !(*env)->ExceptionCheck(env);
    (*env)->ExceptionClear(env);
    if (!found) return 0;
    const char *text = (*env)->GetStringUTFChars(env, name, NULL);
    int on = text && !strcmp(text, "ConnectOK");
    if (text) (*env)->ReleaseStringUTFChars(env, name, text);
    return on;
}

static int run(JNIEnv *env, const char *token, const char *path, char **lines, int count) {
    int committed = 0;
    jclass database = (*env)->FindClass(env, "android/database/sqlite/SQLiteDatabase");
    jclass tools = (*env)->FindClass(env, "android/database/DatabaseUtils");
    jobject db = (*env)->CallStaticObjectMethod(env, database, (*env)->GetStaticMethodID(env, database, "openDatabase",
        "(Ljava/lang/String;Landroid/database/sqlite/SQLiteDatabase$CursorFactory;I)Landroid/database/sqlite/SQLiteDatabase;"),
        (*env)->NewStringUTF(env, path), NULL, 0x10 /* no localized collators; read and write, and never create it */);
    if (failed(env, token, "open") || !db) return 0;

    (*env)->CallVoidMethod(env, db, (*env)->GetMethodID(env, database, "beginTransaction", "()V"));
    if (!failed(env, token, "begin")) {
        jobjectArray values = (*env)->NewObjectArray(env, count - 1, (*env)->FindClass(env, "java/lang/Object"), NULL);
        for (int i = 1; i < count; i++) {
            jstring value = (*env)->NewStringUTF(env, lines[i]);
            (*env)->SetObjectArrayElement(env, values, i - 1, value);
            (*env)->DeleteLocalRef(env, value);
        }
        (*env)->CallVoidMethod(env, db, (*env)->GetMethodID(env, database, "execSQL", "(Ljava/lang/String;[Ljava/lang/Object;)V"),
                               (*env)->NewStringUTF(env, lines[0]), values);
        if (!failed(env, token, "statement")) {
            jlong changed = (*env)->CallStaticLongMethod(env, tools, (*env)->GetStaticMethodID(env, tools, "longForQuery",
                "(Landroid/database/sqlite/SQLiteDatabase;Ljava/lang/String;[Ljava/lang/String;)J"),
                db, (*env)->NewStringUTF(env, "SELECT changes()"), NULL);
            if (!failed(env, token, "count")) {
                LOG("%s changed %lld", token, (long long)changed);
                if (changed == 1) {
                    (*env)->CallVoidMethod(env, db, (*env)->GetMethodID(env, database, "setTransactionSuccessful", "()V"));
                    committed = !failed(env, token, "mark");
                }
            }
        }
        (*env)->CallVoidMethod(env, db, (*env)->GetMethodID(env, database, "endTransaction", "()V"));
        if (failed(env, token, "commit")) committed = 0;
    }
    (*env)->CallVoidMethod(env, db, (*env)->GetMethodID(env, database, "close", "()V"));
    failed(env, token, "close");
    return committed;
}

// Always reports success to Android, which otherwise loads and runs the agent a second time.
JNIEXPORT jint JNICALL Agent_OnAttach(JavaVM *vm, char *options, void *reserved) {
    (void)reserved;
    char *all = strdup(options ? options : ""), *rest = all;
    char *token = strsep(&rest, "|"), *path = strsep(&rest, "|"), *file = rest;
    char *lines[MOST_LINES], *text = NULL;
    size_t space = 0;
    int count = 0, committed = 0;
    FILE *in = path && file ? fopen(file, "r") : NULL;
    if (in) {
        for (ssize_t length; count < MOST_LINES && (length = getline(&text, &space, in)) >= 0;) {
            if (length && text[length - 1] == '\n') text[length - 1] = 0;
            lines[count++] = strdup(text);
        }
        fclose(in);
        free(text);
    }
    JNIEnv *env;
    if ((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6) == JNI_OK && !(*env)->PushLocalFrame(env, 64)) {
        if (hasDrone(env)) LOG("%s drone", token);
        else if (path && !count) LOG("%s failed read", token);
        else if (path) committed = run(env, token, path, lines, count);
        (*env)->PopLocalFrame(env, NULL);
    }
    LOG("%s %s", token, committed ? "done" : "unchanged");
    for (int i = 0; i < count; i++) free(lines[i]);
    free(all);
    return JNI_OK;
}
