#include <stdbool.h>

// The private temporary folder of this test process. See TestFilesBoundary.c.
const char *spinlab_test_files_folder(void);

// Facts for the record of a failed test. See TestNotes.c.
bool spinlab_test_notes_wanted(void);
void spinlab_test_note(const char *kind, const char *test_file, const char *text);
