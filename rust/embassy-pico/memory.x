/* SPDX-FileCopyrightText: 2026 James Harton */
/* SPDX-License-Identifier: Apache-2.0 */

MEMORY {
    BOOT2 : ORIGIN = 0x10000000, LENGTH = 0x100
    FLASH : ORIGIN = 0x10000100, LENGTH = 2048K - 0x100
    RAM   : ORIGIN = 0x20000000, LENGTH = 264K
}
