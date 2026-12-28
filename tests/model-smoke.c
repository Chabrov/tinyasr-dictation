#include "tinyasr.h"
#include <stdio.h>

int main(int argc, char **argv) {
    if (argc != 3) return 2;
    char error[512] = {0};
    tinyasr_models *models = tinyasr_load_file(argv[1], argv[2], error, sizeof(error));
    if (!models) {
        fprintf(stderr, "Ошибка загрузки моделей: %s\n", error);
        return 1;
    }
    const char *languages[] = {"ru", "en", "uk"};
    float silence[16000] = {0};
    for (int i = 0; i < 3; i++) {
        tinyasr_session *session = tinyasr_session_new(models, languages[i], NULL, 4, 0, error, sizeof(error));
        if (!session) {
            fprintf(stderr, "Ошибка сеанса %s: %s\n", languages[i], error);
            tinyasr_free(models);
            return 1;
        }
        tinyasr_session_push(session, silence, 16000);
        tinyasr_session_finish(session);
        tinyasr_session_free(session);
        printf("Сеанс %s проверен\n", languages[i]);
    }
    tinyasr_free(models);
    return 0;
}
