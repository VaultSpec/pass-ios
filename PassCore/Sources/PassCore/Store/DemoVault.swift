#if DEBUG
import Foundation

/// A made-up vault for screenshots and screen recordings. Debug builds only: launch with `-demo`.
/// Nothing here talks to a server; every secret is invented. Same items as the web app's demo.
public enum DemoVault {
    public static let json = #"""
{
 "email": "demo.user@vaultspec.dev",
 "vaults": [
  {
   "id": "v-personal",
   "name": "Personal",
   "icon": "personal",
   "role": "owner"
  },
  {
   "id": "v-work",
   "name": "Work",
   "icon": "work",
   "role": "owner"
  },
  {
   "id": "v-family",
   "name": "Family",
   "icon": "family",
   "role": "editor"
  }
 ],
 "items": [
  {
   "vault": "v-personal",
   "payload": {
    "type": "login",
    "title": "GitHub",
    "username": "demo-user",
    "password": "gh-Demo#2026-Vault",
    "urls": [
     "https://github.com"
    ],
    "favorite": true,
    "totp": "otpauth://totp/GitHub:demo-user?secret=JBSWY3DPEHPK3PXP&issuer=GitHub",
    "passkeys": [
     {
      "id": "pk-github.com",
      "credential_id": "ZGVtby1jcmVkZW50aWFs",
      "rp_id": "github.com",
      "rp_name": "github.com",
      "user_handle": "ZGVtbw",
      "user_name": "demo-user",
      "user_display_name": "Demo User",
      "key": "ZGVtbw",
      "created": "2026-10-02T09:14:00Z"
     }
    ],
    "notes": "Recovery codes are in the attached file."
   }
  },
  {
   "vault": "v-personal",
   "payload": {
    "type": "login",
    "title": "Google",
    "username": "demo.user@vaultspec.dev",
    "password": "Mail!Demo-99-Spec",
    "urls": [
     "https://accounts.google.com"
    ],
    "favorite": true,
    "totp": "otpauth://totp/Google:demo?secret=KRSXG5CTMVRXEZLU&issuer=Google",
    "passkeys": [
     {
      "id": "pk-google.com",
      "credential_id": "ZGVtby1jcmVkZW50aWFs",
      "rp_id": "google.com",
      "rp_name": "google.com",
      "user_handle": "ZGVtbw",
      "user_name": "demo.user@vaultspec.dev",
      "user_display_name": "Demo User",
      "key": "ZGVtbw",
      "created": "2026-10-02T09:14:00Z"
     }
    ]
   }
  },
  {
   "vault": "v-personal",
   "payload": {
    "type": "login",
    "title": "Netflix",
    "username": "demo.user@vaultspec.dev",
    "password": "Pop-corn-42-night",
    "urls": [
     "https://netflix.com"
    ],
    "favorite": false
   }
  },
  {
   "vault": "v-personal",
   "payload": {
    "type": "login",
    "title": "Spotify",
    "username": "demo.user@vaultspec.dev",
    "password": "Lo-fi-beats-2026",
    "urls": [
     "https://spotify.com"
    ],
    "favorite": false
   }
  },
  {
   "vault": "v-personal",
   "payload": {
    "type": "login",
    "title": "Amazon",
    "username": "demo.user@vaultspec.dev",
    "password": "Prime-Day-Demo-7",
    "urls": [
     "https://amazon.com"
    ],
    "passkeys": [
     {
      "id": "pk-amazon.com",
      "credential_id": "ZGVtby1jcmVkZW50aWFs",
      "rp_id": "amazon.com",
      "rp_name": "amazon.com",
      "user_handle": "ZGVtbw",
      "user_name": "demo.user@vaultspec.dev",
      "user_display_name": "Demo User",
      "key": "ZGVtbw",
      "created": "2026-10-02T09:14:00Z"
     }
    ],
    "favorite": false
   }
  },
  {
   "vault": "v-personal",
   "payload": {
    "type": "login",
    "title": "Apple ID",
    "username": "demo.user@vaultspec.dev",
    "password": "Orchard-Demo-31",
    "urls": [
     "https://apple.com"
    ],
    "favorite": false
   }
  },
  {
   "vault": "v-personal",
   "payload": {
    "type": "card",
    "title": "Visa Signature",
    "cardholder": "Demo User",
    "number": "4242424242424242",
    "expiry": "08/29",
    "cvv": "123",
    "favorite": false
   }
  },
  {
   "vault": "v-personal",
   "payload": {
    "type": "wifi",
    "title": "Home Wi-Fi",
    "ssid": "HomeNet-5G",
    "password": "welcome-home-2026",
    "security": "WPA3",
    "favorite": false
   }
  },
  {
   "vault": "v-personal",
   "payload": {
    "type": "note",
    "title": "Travel checklist",
    "notes": "Passport\nCharger\nHeadphones\nTravel adapter",
    "favorite": false
   }
  },
  {
   "vault": "v-personal",
   "payload": {
    "type": "identity",
    "title": "Me",
    "full_name": "Demo User",
    "email": "demo.user@vaultspec.dev",
    "phone": "+1 555 0100",
    "favorite": false
   }
  },
  {
   "vault": "v-personal",
   "payload": {
    "type": "one_time_code",
    "title": "Discord",
    "issuer": "Discord",
    "username": "demo#2026",
    "totp": "otpauth://totp/Discord:demo?secret=MFRGGZDFMZTWQ2LK&issuer=Discord",
    "favorite": false
   }
  },
  {
   "vault": "v-work",
   "payload": {
    "type": "login",
    "title": "Slack",
    "username": "demo@acme.dev",
    "password": "Ship-it-Friday-9",
    "urls": [
     "https://acme.slack.com"
    ],
    "favorite": true,
    "totp": "otpauth://totp/Slack:demo?secret=GEZDGNBVGY3TQOJQ&issuer=Slack"
   }
  },
  {
   "vault": "v-work",
   "payload": {
    "type": "login",
    "title": "AWS Console",
    "username": "demo-admin",
    "password": "Cloud-Demo-Root-1",
    "urls": [
     "https://aws.amazon.com"
    ],
    "totp": "otpauth://totp/AWS:demo-admin?secret=ONSWG4TFOQ2DCMZU&issuer=AWS",
    "favorite": false
   }
  },
  {
   "vault": "v-work",
   "payload": {
    "type": "login",
    "title": "Figma",
    "username": "demo@acme.dev",
    "password": "Frames-and-Vectors",
    "urls": [
     "https://figma.com"
    ],
    "passkeys": [
     {
      "id": "pk-figma.com",
      "credential_id": "ZGVtby1jcmVkZW50aWFs",
      "rp_id": "figma.com",
      "rp_name": "figma.com",
      "user_handle": "ZGVtbw",
      "user_name": "demo@acme.dev",
      "user_display_name": "Demo User",
      "key": "ZGVtbw",
      "created": "2026-10-02T09:14:00Z"
     }
    ],
    "favorite": false
   }
  },
  {
   "vault": "v-work",
   "payload": {
    "type": "server",
    "title": "Staging server",
    "url": "https://staging.acme.dev",
    "username": "deploy",
    "password": "stg-Demo-7788",
    "favorite": false
   }
  },
  {
   "vault": "v-work",
   "payload": {
    "type": "api_credential",
    "title": "Stripe test key",
    "credential": "sk_test_DEMO1234567890",
    "key_type": "secret",
    "hostname": "api.stripe.com",
    "favorite": false
   }
  },
  {
   "vault": "v-work",
   "payload": {
    "type": "database",
    "title": "Postgres",
    "db_type": "postgres",
    "hostname": "db.acme.dev",
    "port": "5432",
    "database": "app",
    "username": "app",
    "password": "dev-db-pass",
    "favorite": false
   }
  },
  {
   "vault": "v-work",
   "payload": {
    "type": "ssh_key",
    "title": "Build box",
    "key_type": "ed25519",
    "public_key": "ssh-ed25519 AAAADEMO demo@acme",
    "passphrase": "demo",
    "favorite": false
   }
  },
  {
   "vault": "v-family",
   "payload": {
    "type": "login",
    "title": "Disney+",
    "username": "family@vaultspec.dev",
    "password": "Mickey-Demo-2026",
    "urls": [
     "https://disneyplus.com"
    ],
    "favorite": false
   }
  },
  {
   "vault": "v-family",
   "payload": {
    "type": "bank_account",
    "title": "Joint savings",
    "bank_name": "Demo Bank",
    "account_number": "000123456789",
    "favorite": false
   }
  }
 ]
}
"""#
}
#endif
