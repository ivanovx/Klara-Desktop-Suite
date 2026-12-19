// Package pam checks passwords with the system's PAM and hashes new ones
// with libxcrypt. The libraries are loaded at run time by soname, so no
// development headers are needed; both ABIs are stable.
package pam

/*
#define _GNU_SOURCE
#cgo LDFLAGS: -ldl
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>

typedef struct pam_handle pam_handle_t;
struct pam_message { int msg_style; const char *msg; };
struct pam_response { char *resp; int resp_retcode; };
struct pam_conv {
	int (*conv)(int, const struct pam_message **, struct pam_response **, void *);
	void *appdata_ptr;
};
typedef int (*start_fn)(const char *, const char *, const struct pam_conv *, pam_handle_t **);
typedef int (*start_confdir_fn)(const char *, const char *, const struct pam_conv *, const char *, pam_handle_t **);
typedef int (*handle_fn)(pam_handle_t *, int);
typedef char *(*crypt_ra_fn)(const char *, const char *, void **, int *);
typedef char *(*gensalt_fn)(const char *, unsigned long, const char *, int);

static void *sym(const char *lib, const char *name) {
	void *h = dlopen(lib, RTLD_NOW | RTLD_GLOBAL); // counted; stays loaded
	return h ? dlsym(h, name) : NULL;
}

enum { SUCCESS = 0, BUF_ERR = 5, CONV_ERR = 19, ECHO_OFF = 1 };

// Answers hidden prompts with the password and ignores messages. A visible
// prompt (a user name, a one-time code) cannot be answered here.
static int converse(int n, const struct pam_message **msg, struct pam_response **out, void *data) {
	if (n <= 0 || n > 32) return CONV_ERR;
	struct pam_response *r = calloc(n, sizeof(*r));
	if (!r) return BUF_ERR;
	for (int i = 0; i < n; i++) {
		if (msg[i]->msg_style == ECHO_OFF) r[i].resp = strdup(data);
		else if (msg[i]->msg_style == 2) {
			for (int k = 0; k < i; k++) if (r[k].resp) { explicit_bzero(r[k].resp, strlen(r[k].resp)); free(r[k].resp); }
			free(r);
			return CONV_ERR;
		}
	}
	*out = r;
	return SUCCESS;
}

static int check(const char *service, const char *user, char *password, const char *confdir) {
	start_fn pam_start = (start_fn)sym("libpam.so.0", "pam_start");
	start_confdir_fn pam_start_confdir = (start_confdir_fn)sym("libpam.so.0", "pam_start_confdir");
	handle_fn pam_authenticate = (handle_fn)sym("libpam.so.0", "pam_authenticate");
	handle_fn pam_end = (handle_fn)sym("libpam.so.0", "pam_end");
	if (!pam_start || !pam_authenticate || !pam_end || (confdir && !pam_start_confdir)) return -1;
	struct pam_conv conv = {converse, password};
	pam_handle_t *h = NULL;
	int rc = confdir ? pam_start_confdir(service, user, &conv, confdir, &h) : pam_start(service, user, &conv, &h);
	if (rc != SUCCESS) return -1;
	rc = pam_authenticate(h, 0);
	pam_end(h, rc);
	return rc;
}

static void wipe(char *s) { explicit_bzero(s, strlen(s)); free(s); }

static char *hash(const char *password) {
	gensalt_fn crypt_gensalt_ra = (gensalt_fn)sym("libcrypt.so.1", "crypt_gensalt_ra");
	crypt_ra_fn crypt_ra = (crypt_ra_fn)sym("libcrypt.so.1", "crypt_ra");
	if (!crypt_gensalt_ra) crypt_gensalt_ra = (gensalt_fn)sym("libcrypt.so.2", "crypt_gensalt_ra");
	if (!crypt_ra) crypt_ra = (crypt_ra_fn)sym("libcrypt.so.2", "crypt_ra");
	if (!crypt_gensalt_ra || !crypt_ra) return NULL;
	// yescrypt with the library's own salt and cost.
	char *salt = crypt_gensalt_ra("$y$", 0, NULL, 0);
	if (!salt) salt = crypt_gensalt_ra("$6$", 0, NULL, 0);
	if (!salt) return NULL;
	void *data = NULL;
	int size = 0;
	char *h = crypt_ra(password, salt, &data, &size);
	char *out = h && h[0] == '$' ? strdup(h) : NULL;
	if (data) { explicit_bzero(data, size); free(data); }
	free(salt);
	return out;
}
*/
import "C"

import (
	"errors"
	"os"
	"strings"
	"unsafe"
)

var (
	ErrWrongPassword = errors.New("wrong password")
	ErrUnavailable   = errors.New("password checking is not available")
)

// Checker authenticates with one PAM service.
type Checker struct {
	Service string
	ConfDir string // only for tests; "" is the system's
}

// System uses /etc/pam.d/klara, or "login" where Klara is not installed.
func System() Checker {
	if _, err := os.Stat("/etc/pam.d/klara"); err == nil {
		return Checker{Service: "klara"}
	}
	return Checker{Service: "login"}
}

// Check blocks, for about two seconds when the password is wrong.
func (c Checker) Check(user, password string) error {
	if strings.ContainsRune(password, 0) {
		return ErrWrongPassword
	}
	s, u, p := C.CString(c.Service), C.CString(user), C.CString(password)
	defer C.free(unsafe.Pointer(s))
	defer C.free(unsafe.Pointer(u))
	defer C.wipe(p)
	var dir *C.char
	if c.ConfDir != "" {
		dir = C.CString(c.ConfDir)
		defer C.free(unsafe.Pointer(dir))
	}
	switch C.check(s, u, p, dir) {
	case C.SUCCESS:
		return nil
	case 7, 10, 11: // AUTH_ERR, USER_UNKNOWN, MAXTRIES
		return ErrWrongPassword
	}
	return ErrUnavailable
}

// Hash makes an /etc/shadow hash.
func Hash(password string) (string, error) {
	if strings.ContainsRune(password, 0) {
		return "", errors.New("bad password")
	}
	p := C.CString(password)
	defer C.wipe(p)
	h := C.hash(p)
	if h == nil {
		return "", errors.New("cannot hash the password")
	}
	defer C.free(unsafe.Pointer(h))
	return C.GoString(h), nil
}
